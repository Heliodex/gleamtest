import gleam/float
import gleam/json
import gleam/list
import gleam/option.{Some}
import gleam/string
import gleeunit
import gleeunit/should
import lustre/element
import page
import shared.{Todo, TodoList}
import spring

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn todo_round_trip_test() {
  let task = Todo(id: 7, title: "Buy milk", done: False)

  task
  |> shared.todo_to_json
  |> json.to_string
  |> json.parse(shared.todo_decoder())
  |> should.equal(Ok(task))
}

pub fn todo_list_round_trip_test() {
  let list =
    TodoList(todos: [
      Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
      Todo(id: 2, title: "Ship it", done: False),
    ])

  list
  |> shared.todo_list_codec().to_json
  |> json.to_string
  |> json.parse(shared.todo_list_codec().decoder)
  |> should.equal(Ok(list))
}

pub fn add_todo_decoder_rejects_wrong_types_test() {
  // The decoder bundled in the RemoteFunc is the validation step: a payload with the wrong shape must not reach either callback.
  "{\"title\":42}"
  |> json.parse(shared.add_todo_func().request.decoder)
  |> should.be_error()

  "{\"id\":\"one\"}"
  |> json.parse(shared.toggle_todo_func().request.decoder)
  |> should.be_error()
}

pub fn page_model_round_trip_test() {
  let model =
    page.Model(
      todos: [Todo(id: 3, title: "Hydrate me", done: False)],
      draft: "partial",
      busy: True,
      error: Some("oops"),
      motion: page.no_motion(),
    )

  model
  |> page.model_to_json
  |> json.to_string
  |> json.parse(page.model_decoder())
  |> should.equal(Ok(model))
}

pub fn page_view_renders_todos_and_forms_test() {
  // This is the HTML the server emits before any JavaScript runs, and what the client hydrates against.
  let model =
    page.model_with_todos([
      Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
      Todo(id: 2, title: "Ship it", done: False),
    ])
  let html = element.to_string(page.view(model))

  string.contains(html, "Write the Gleam Tasks app") |> should.be_true()
  string.contains(html, "Ship it") |> should.be_true()
  string.contains(html, "action=\"/todos/add\"") |> should.be_true()
  string.contains(html, "action=\"/todos/toggle\"") |> should.be_true()
  string.contains(html, "action=\"/todos/delete\"") |> should.be_true()
}

pub fn page_view_renders_move_buttons_test() {
  let model =
    page.model_with_todos([
      Todo(id: 1, title: "First", done: False),
      Todo(id: 2, title: "Second", done: False),
    ])
  let html = element.to_string(page.view(model))

  string.contains(html, "action=\"/todos/move\"") |> should.be_true()
  // The first todo can't go up and the last can't go down.
  string.contains(html, "aria-label=\"Move up “First”\" disabled")
  |> should.be_true()
  string.contains(html, "aria-label=\"Move down “Second”\" disabled")
  |> should.be_true()
  string.contains(html, "aria-label=\"Move down “First”\" disabled")
  |> should.be_false()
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
  let a = Todo(id: 1, title: "a", done: False)
  let b = Todo(id: 2, title: "b", done: False)
  let c = Todo(id: 3, title: "c", done: False)

  shared.move_todo([a, b, c], 1, 2) |> should.equal([b, c, a])
  shared.move_todo([a, b, c], 3, 0) |> should.equal([c, a, b])
  shared.move_todo([a, b, c], 2, 99) |> should.equal([a, c, b])
  shared.move_todo([a, b, c], 2, -5) |> should.equal([b, a, c])
  shared.move_todo([a, b, c], 42, 0) |> should.equal([a, b, c])
}

pub fn move_todo_request_round_trip_test() {
  let req = shared.MoveTodoRequest(id: 4, index: 1)

  req
  |> shared.move_todo_func().request.to_json
  |> json.to_string
  |> json.parse(shared.move_todo_func().request.decoder)
  |> should.equal(Ok(req))
}

pub fn field_helpers_test() {
  page.field_int([#("id", "41")], "id", 0) |> should.equal(41)
  page.field_int([#("id", "banana")], "id", 7) |> should.equal(7)
  page.field_int([], "id", 7) |> should.equal(7)
  page.field_string([#("title", "Buy milk")], "title")
  |> should.equal("Buy milk")
  page.field_string([], "title") |> should.equal("")
}
