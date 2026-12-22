import forms
import gleam/float
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit
import gleeunit/should
import lustre/element
import page
import shared.{type Todo as TodoType, Board, High, Low, Medium, Project, Todo}
import spring

pub fn main() -> Nil {
  gleeunit.main()
}

fn task(id: Int, title: String, done: Bool) -> TodoType {
  Todo(
    id:,
    title:,
    notes: "",
    done:,
    priority: Medium,
    due: None,
    project_id: 1,
  )
}

pub fn todo_round_trip_test() {
  let task =
    Todo(
      id: 7,
      title: "Buy milk",
      notes: "oat if available",
      done: False,
      priority: Low,
      due: Some("2027-01-15"),
      project_id: 3,
    )

  task
  |> shared.todo_to_json
  |> json.to_string
  |> json.parse(shared.todo_decoder())
  |> should.equal(Ok(task))
}

pub fn board_round_trip_test() {
  let board =
    Board(
      todos: [
        Todo(..task(1, "Write the Gleam Tasks app", True), priority: High),
        Todo(..task(2, "Ship it", False), due: Some("2026-12-24")),
      ],
      projects: [Project(id: 1, name: "Inbox"), Project(id: 2, name: "Work")],
      revision: 0,
    )

  board
  |> shared.board_codec().to_json
  |> json.to_string
  |> json.parse(shared.board_codec().decoder)
  |> should.equal(Ok(board))
}

pub fn add_todo_decoder_rejects_wrong_types_test() {
  // The decoder bundled in the RemoteFunc is the validation step: a payload with the wrong shape must not reach either callback.
  "{\"title\":42,\"project_id\":1,\"priority\":\"high\",\"due\":null,\"notes\":\"\"}"
  |> json.parse(shared.add_todo_func().request.decoder)
  |> should.be_error()

  "{\"id\":1,\"title\":\"x\",\"project_id\":1,\"priority\":\"urgent\",\"due\":null,\"notes\":\"\"}"
  |> json.parse(shared.add_todo_func().request.decoder)
  |> should.be_error()

  "{\"id\":\"one\"}"
  |> json.parse(shared.toggle_todo_func().request.decoder)
  |> should.be_error()
}

pub fn priority_and_due_helpers_test() {
  shared.priority_from_string("high") |> should.equal(Ok(High))
  shared.priority_from_string("urgent") |> should.equal(Error(Nil))
  shared.priority_or_medium("urgent") |> should.equal(Medium)
  shared.priority_from_int(0) |> should.equal(Low)
  shared.priority_from_int(99) |> should.equal(Medium)

  shared.valid_due_date("2026-02-29") |> should.be_false()
  shared.valid_due_date("2028-02-29") |> should.be_true()
  shared.valid_due_date("2026-13-01") |> should.be_false()
  shared.valid_due_date("2026-1-05") |> should.be_false()
  shared.valid_due_date("tomorrow") |> should.be_false()
  shared.parse_due("") |> should.equal(None)
  shared.parse_due("2027-06-30") |> should.equal(Some("2027-06-30"))
}

pub fn page_model_round_trip_test() {
  let model =
    page.Model(
      todos: [
        Todo(..task(3, "Hydrate me", False), priority: High),
      ],
      projects: [Project(id: 1, name: "Inbox")],
      today: "2026-12-17",
      draft: "partial",
      busy: True,
      error: Some("oops"),
      selected_project: None,
      search: "",
      status_filter: page.AllTasks,
      sort_order: page.ManualOrder,
      motion: page.no_motion(),
      revision: 7,
      latest: None,
      field_errors: None,
    )

  model
  |> page.model_to_json
  |> json.to_string
  |> json.parse(page.model_decoder())
  |> should.equal(Ok(model))
}

pub fn page_model_decoder_rejects_unknown_version_test() {
  let model = page.initial_model()

  model
  |> page.model_to_json
  |> json.to_string
  |> string.replace("\"version\":3", "\"version\":99")
  |> json.parse(page.model_decoder())
  |> should.be_error()
}

pub fn page_view_renders_todos_and_forms_test() {
  // This is the HTML the server emits before any JavaScript runs, and what the client hydrates against.
  let model =
    page.model_with_board(
      Board(
        todos: [
          task(1, "Write the Gleam Tasks app", True),
          task(2, "Ship it", False),
        ],
        projects: [Project(id: 1, name: "Inbox")],
        revision: 0,
      ),
      "2026-12-17",
    )
  let html = element.to_string(page.view(model))

  string.contains(html, "Write the Gleam Tasks app") |> should.be_true()
  string.contains(html, "Ship it") |> should.be_true()
  string.contains(html, "action=\"/todos/add\"") |> should.be_true()
  string.contains(html, "action=\"/todos/toggle\"") |> should.be_true()
  string.contains(html, "action=\"/todos/delete\"") |> should.be_true()
}

pub fn page_view_renders_move_buttons_test() {
  let model =
    page.model_with_board(
      Board(
        todos: [task(1, "First", False), task(2, "Second", False)],
        projects: [Project(id: 1, name: "Inbox")],
        revision: 0,
      ),
      "",
    )
  let html = element.to_string(page.view(model))

  string.contains(html, "action=\"/todos/move\"") |> should.be_true()
  // The first todo cannot go up, and the last cannot go down.
  string.contains(html, "aria-label=\"Move up “First”\" disabled")
  |> should.be_true()
  string.contains(html, "aria-label=\"Move down “Second”\" disabled")
  |> should.be_true()
  string.contains(html, "aria-label=\"Move down “First”\" disabled")
  |> should.be_false()
}

pub fn page_view_renders_projects_badges_and_edit_test() {
  let model =
    page.model_with_board(
      Board(
        todos: [
          Todo(
            ..task(1, "Inbox task", False),
            priority: High,
            due: Some("2020-01-01"),
          ),
          Todo(..task(2, "Work task", True), project_id: 2),
        ],
        projects: [Project(id: 1, name: "Inbox"), Project(id: 2, name: "Work")],
        revision: 0,
      ),
      "2026-12-17",
    )
  let html = element.to_string(page.view(model))

  string.contains(html, "Inbox (1)") |> should.be_true()
  string.contains(html, "Work (0)") |> should.be_true()
  string.contains(html, "action=\"/projects/add\"") |> should.be_true()
  string.contains(html, "action=\"/todos/edit\"") |> should.be_true()
  string.contains(html, "High priority") |> should.be_true()
  string.contains(html, "Overdue 2020-01-01") |> should.be_true()
  // The delete-project form is shown only for a selected project.
  string.contains(html, "Delete project") |> should.be_false()
}

pub fn page_view_filters_by_project_search_and_status_test() {
  let base =
    page.model_with_board(
      Board(
        todos: [
          task(1, "Buy milk", False),
          Todo(..task(2, "Write report", True), notes: "figures", project_id: 2),
        ],
        projects: [Project(id: 1, name: "Inbox"), Project(id: 2, name: "Work")],
        revision: 0,
      ),
      "",
    )

  let by_project =
    page.view(page.Model(..base, selected_project: Some(2)))
    |> element.to_string
  string.contains(by_project, "Write report") |> should.be_true()
  string.contains(by_project, "Buy milk") |> should.be_false()
  string.contains(by_project, "Delete project") |> should.be_true()

  let by_search =
    page.view(page.Model(..base, search: "figures")) |> element.to_string
  string.contains(by_search, "Write report") |> should.be_true()
  string.contains(by_search, "Buy milk") |> should.be_false()

  let by_status =
    page.view(page.Model(..base, status_filter: page.CompletedTasks))
    |> element.to_string
  string.contains(by_status, "Write report") |> should.be_true()
  string.contains(by_status, "Buy milk") |> should.be_false()
}

pub fn page_view_renders_empty_state_test() {
  let html = element.to_string(page.view(page.initial_model()))

  string.contains(html, "No tasks yet") |> should.be_true()
}

pub fn spring_settles_on_target_test() {
  let settled =
    list.repeat(Nil, 120)
    |> list.fold(spring.new(0.0, 1.0), fn(s, _) { spring.step(s, 1.0 /. 60.0) })

  spring.at_rest(settled) |> should.be_true()
}

pub fn spring_overshoots_slightly_test() {
  // Underdamped on purpose: the peak should pass the target, but not by much.
  let peak =
    list.repeat(Nil, 60)
    |> list.fold(#(spring.new(0.0, 1.0), 0.0), fn(acc, _) {
      let s = spring.step(acc.0, 1.0 /. 60.0)
      #(s, float.max(acc.1, s.position))
    })

  { peak.1 >. 1.0 && peak.1 <. 1.1 } |> should.be_true()
}

pub fn move_todo_test() {
  let a = task(1, "a", False)
  let b = task(2, "b", False)
  let c = task(3, "c", False)

  shared.move_todo([a, b, c], 1, 2) |> should.equal([b, c, a])
  shared.move_todo([a, b, c], 3, 0) |> should.equal([c, a, b])
  shared.move_todo([a, b, c], 2, 99) |> should.equal([a, c, b])
  shared.move_todo([a, b, c], 2, -5) |> should.equal([b, a, c])
  shared.move_todo([a, b, c], 42, 0) |> should.equal([a, b, c])
}

pub fn move_todo_in_project_test() {
  let a = task(1, "a", False)
  let b = Todo(..task(2, "b", False), project_id: 2)
  let c = task(3, "c", False)
  let d = Todo(..task(4, "d", False), project_id: 2)

  // Moving within project 1 leaves project 2 in place, and the converse.
  shared.move_todo_in_project([a, b, c, d], 3, 0) |> should.equal([c, b, a, d])
  shared.move_todo_in_project([a, b, c, d], 2, 1) |> should.equal([a, d, c, b])
  shared.move_todo_in_project([a, b, c, d], 42, 0)
  |> should.equal([a, b, c, d])
}

pub fn move_todo_request_round_trip_test() {
  let req = shared.MoveTodoRequest(id: 4, index: 1)

  req
  |> shared.move_todo_func().request.to_json
  |> json.to_string
  |> json.parse(shared.move_todo_func().request.decoder)
  |> should.equal(Ok(req))
}

pub fn form_schemas_build_requests_test() {
  forms.read(forms.add_todo(), [
    #("title", "  Report "),
    #("project_id", "2"),
    #("priority", "high"),
    #("due", "2028-02-29"),
    #("notes", " figures "),
  ])
  |> should.equal(
    Ok(shared.AddTodoRequest(
      title: "Report",
      project_id: 2,
      priority: High,
      due: Some("2028-02-29"),
      notes: "figures",
    )),
  )

  forms.read(forms.edit_todo(), [
    #("id", "9"),
    #("title", "Report v2"),
    #("notes", ""),
    #("priority", "urgent"),
    #("due", "  "),
  ])
  |> should.equal(
    Ok(shared.EditTodoRequest(
      id: 9,
      title: "Report v2",
      notes: "",
      priority: Medium,
      due: None,
    )),
  )
}

pub fn form_schemas_refuse_with_a_message_for_each_field_test() {
  forms.read(forms.add_todo(), [
    #("title", " "),
    #("project_id", "1"),
    #("due", "2027-02-29"),
  ])
  |> should.equal(
    Error([
      #("title", shared.empty_title_message),
      #("due", shared.invalid_due_message),
    ]),
  )

  forms.read(forms.add_todo(), [
    #("title", "Report"),
    #("project_id", "1"),
    #("due", "2027-02-29"),
  ])
  |> should.equal(Error([#("due", shared.invalid_due_message)]))

  forms.read(forms.add_project(), [])
  |> should.equal(Error([#("name", shared.empty_project_name_message)]))

  forms.read(forms.toggle_todo(), [#("id", "banana")])
  |> should.be_error
}

// The shared rules refuse a blank title or name, and hand back the trimmed value otherwise, so the client, RPC handler, and form path all agree.
pub fn validate_add_todo_test() {
  shared.validate_add_todo(shared.AddTodoRequest(
    title: "   ",
    project_id: 1,
    priority: Medium,
    due: None,
    notes: "",
  ))
  |> should.equal(Error(shared.empty_title_message))

  shared.validate_add_todo(shared.AddTodoRequest(
    title: "  Buy milk  ",
    project_id: 1,
    priority: Medium,
    due: None,
    notes: "",
  ))
  |> should.equal(
    Ok(shared.AddTodoRequest(
      title: "Buy milk",
      project_id: 1,
      priority: Medium,
      due: None,
      notes: "",
    )),
  )
}

pub fn validate_edit_todo_test() {
  shared.validate_edit_todo(shared.EditTodoRequest(
    id: 1,
    title: "",
    notes: "",
    priority: Low,
    due: None,
  ))
  |> should.equal(Error(shared.empty_title_message))

  shared.validate_edit_todo(shared.EditTodoRequest(
    id: 1,
    title: " Renamed ",
    notes: "",
    priority: Low,
    due: None,
  ))
  |> should.equal(
    Ok(shared.EditTodoRequest(
      id: 1,
      title: "Renamed",
      notes: "",
      priority: Low,
      due: None,
    )),
  )
}

pub fn validate_add_project_test() {
  shared.validate_add_project(shared.AddProjectRequest(name: " \t "))
  |> should.equal(Error(shared.empty_project_name_message))

  shared.validate_add_project(shared.AddProjectRequest(name: " Work "))
  |> should.equal(Ok(shared.AddProjectRequest(name: "Work")))
}

pub fn validate_due_refusal_test() {
  // A date that does not exist is refused with the shared message, on both add and edit.
  shared.validate_add_todo(shared.AddTodoRequest(
    title: "Pay rent",
    project_id: 1,
    priority: shared.Medium,
    due: Some("2027-02-29"),
    notes: "",
  ))
  |> should.equal(Error(shared.invalid_due_message))

  shared.validate_edit_todo(shared.EditTodoRequest(
    id: 1,
    title: "Pay rent",
    notes: "",
    priority: shared.Medium,
    due: Some("2027-13-01"),
  ))
  |> should.equal(Error(shared.invalid_due_message))

  // A blank title is refused before a bad date.
  shared.validate_add_todo(shared.AddTodoRequest(
    title: " ",
    project_id: 1,
    priority: shared.Medium,
    due: Some("2027-02-29"),
    notes: "",
  ))
  |> should.equal(Error(shared.empty_title_message))

  // An absent date is kept absent, and a real one passes through.
  shared.check_todo_fields(" Pay rent ", None)
  |> should.equal(Ok(#("Pay rent", None)))
  shared.check_todo_fields("Pay rent", Some("2028-02-29"))
  |> should.equal(Ok(#("Pay rent", Some("2028-02-29"))))
}

fn refused_edit() -> page.Model {
  let board =
    shared.Board(
      todos: [task(3, "Old title", False)],
      projects: [shared.Project(1, "Inbox")],
      revision: 1,
    )
  page.refuse(
    page.model_with_board(board, "2026-01-01"),
    Some(page.EditTaskForm(3)),
    [#("title", " "), #("notes", "kept notes")],
    [#("title", shared.empty_title_message)],
  )
}

pub fn a_refused_form_shows_its_message_by_the_input_test() {
  let html = page.view(refused_edit()) |> element.to_string
  string.contains(html, "id=\"edit-task-3-title-error\"") |> should.be_true
  string.contains(html, "aria-describedby=\"edit-task-3-title-error\"")
  |> should.be_true
  // The edit is open, what was typed is still there, and there is no banner.
  string.contains(html, "<details class=\"todo__edit\" open")
  |> should.be_true
  string.contains(html, "kept notes") |> should.be_true
  string.contains(html, "class=\"error\"") |> should.be_false
}

pub fn a_refused_form_survives_hydration_test() {
  let model = refused_edit()
  page.model_to_json(model)
  |> json.to_string
  |> json.parse(page.model_decoder())
  |> should.equal(Ok(model))
}

pub fn a_problem_with_a_hidden_field_goes_in_the_banner_test() {
  let model =
    page.refuse(page.initial_model(), None, [], [#("id", "id is not a number")])
  model.field_errors |> should.equal(None)
  model.error |> should.equal(Some("id is not a number"))
}
