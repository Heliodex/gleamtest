//// The universal half of the page: model, messages and view. This module is rendered by the server (Erlang) into the initial HTML and hydrated by the client (JavaScript), so it must stay free of target-specific code – the update loop's effects live in the client.

import forms
import gleam/dict
import gleam/dynamic/decode.{type Decoder}
import gleam/float
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/order.{Eq, Gt, Lt}
import gleam/result
import gleam/string
import listkit.{type Motion, type Slot}
import lustre/attribute
import lustre/element.{type Element, none}
import lustre/element/html
import lustre/element/keyed
import lustre/event
import remote.{type RpcError}
import shared.{
  type Board, type Priority, type Project, type Todo, High, Low, Medium,
}

/// Which tasks are shown by completion state.
pub type StatusFilter {
  AllTasks
  ActiveTasks
  CompletedTasks
}

/// How the shown tasks are ordered. `ManualOrder` is the stored order that dragging edits.
pub type SortOrder {
  ManualOrder
  DueOrder
  PriorityOrder
}

/// The forms that have inputs which a message can be shown under.
pub type FormId {
  AddTaskForm
  EditTaskForm(id: Int)
  AddProjectForm
}

/// What a refused form shows under its inputs. `values` are what was typed, which only the server fills in, because it renders the page again and the browser otherwise still holds them.
pub type FormErrors {
  FormErrors(
    form: FormId,
    values: List(#(String, String)),
    errors: List(#(String, String)),
  )
}

pub type Model {
  Model(
    todos: List(Todo),
    projects: List(Project),
    /// The revision of the board that is on screen.
    revision: Int,
    /// The newest board received from the server, which may be waiting for a request or a drag to finish.
    latest: Option(Board),
    today: String,
    draft: String,
    busy: Bool,
    error: Option(String),
    field_errors: Option(FormErrors),
    selected_project: Option(Int),
    search: String,
    status_filter: StatusFilter,
    sort_order: SortOrder,
    motion: Motion(Todo),
  )
}

pub fn no_motion() -> Motion(Todo) {
  listkit.no_motion()
}

pub type Message {
  UserTypedTitle(String)
  /// The person changed an input that was showing an error.
  UserEditedField(form: FormId, name: String)
  // Form submissions carry their fields as name/value pairs on both paths: with JavaScript `on_submit` supplies them from `FormData`, without it the browser posts them url-encoded and the server parses the same shape.
  UserSubmittedAddForm(List(#(String, String)))
  UserSubmittedToggleForm(List(#(String, String)))
  UserSubmittedDeleteForm(List(#(String, String)))
  UserSubmittedEditForm(List(#(String, String)))
  UserSubmittedMoveForm(List(#(String, String)))
  UserSubmittedAddProjectForm(List(#(String, String)))
  UserSubmittedDeleteProjectForm(List(#(String, String)))
  UserSelectedProject(Option(Int))
  UserTypedSearch(String)
  UserChangedStatusFilter(String)
  UserChangedSortOrder(String)
  BoardReturned(Result(Board, RpcError))
  /// A board that the server pushed over the event stream.
  BoardPushed(Board)
  /// A tick from the client's clock, so that overdue badges follow the date while a page stays open.
  ClockTicked
  /// A `requestAnimationFrame` tick, carrying its timestamp in milliseconds.
  AnimationFrame(Float)
  /// Pointer pressed on a todo's drag handle, at this clientY.
  UserPressedHandle(id: Int, y: Float)
  /// Arrow key on a focused handle: -1 moves the todo up, 1 down.
  UserNudgedHandle(id: Int, delta: Int)
  // The rest are raised by the client's own effects, never by the view.
  /// Slots measured after a handle press; the drag can start.
  DragMeasured(id: Int, y: Float, slots: List(Slot))
  /// Slots measured after an arrow key; the move can animate.
  NudgeMeasured(id: Int, delta: Int, slots: List(Slot))
  PointerMoved(y: Float)
  PointerReleased
}

/// The model both sides agree on when there is nothing server-side to show: the server renders `view(model_with_board(board, today))` from its store, serialises that model into the page, and the client hydrates from the JSON.
pub fn initial_model() -> Model {
  Model(
    todos: [],
    projects: [],
    revision: 0,
    latest: None,
    today: "",
    draft: "",
    busy: False,
    error: None,
    field_errors: None,
    selected_project: None,
    search: "",
    status_filter: AllTasks,
    sort_order: ManualOrder,
    motion: no_motion(),
  )
}

/// The form that edits the task named by the submitted `id` field.
pub fn edit_form_id(fields: List(#(String, String))) -> Option(FormId) {
  list.key_find(fields, forms.id_field)
  |> result.try(int.parse)
  |> result.map(EditTaskForm)
  |> option.from_result
}

/// Show why a form was refused: under the inputs that can be seen, and otherwise in the banner, which is where problems with hidden fields go.
pub fn refuse(
  model: Model,
  form: Option(FormId),
  values: List(#(String, String)),
  errors: List(#(String, String)),
) -> Model {
  let visible = [
    forms.title_field,
    forms.notes_field,
    forms.priority_field,
    forms.due_field,
    forms.name_field,
  ]
  let #(shown, hidden) =
    list.partition(errors, fn(error) {
      option.is_some(form) && list.contains(visible, error.0)
    })
  Model(
    ..model,
    field_errors: case form, shown {
      Some(form), [_, ..] -> Some(FormErrors(form:, values:, errors: shown))
      _, _ -> None
    },
    error: list.first(hidden)
      |> result.map(fn(error) { error.1 })
      |> option.from_result,
  )
}

/// Stop showing the error for 1 input, keeping the rest.
pub fn clear_field_error(model: Model, form: FormId, name: String) -> Model {
  case model.field_errors {
    Some(refused) if refused.form == form -> {
      let errors = list.filter(refused.errors, fn(error) { error.0 != name })
      Model(..model, field_errors: Some(FormErrors(..refused, errors:)))
    }
    _ -> model
  }
}

fn field_error(model: Model, form: FormId, name: String) -> Option(String) {
  case model.field_errors {
    Some(refused) if refused.form == form ->
      list.key_find(refused.errors, name) |> option.from_result
    _ -> None
  }
}

/// What the person had typed into an input of a refused form, or else `fallback`.
fn typed(model: Model, form: FormId, name: String, fallback: String) -> String {
  case model.field_errors {
    Some(refused) if refused.form == form ->
      result.unwrap(list.key_find(refused.values, name), fallback)
    _ -> fallback
  }
}

fn error_id(form: FormId, name: String) -> String {
  case form {
    AddTaskForm -> "add-task-" <> name
    EditTaskForm(id) -> "edit-task-" <> int.to_string(id) <> "-" <> name
    AddProjectForm -> "add-project-" <> name
  }
  <> "-error"
}

/// The attributes that mark an input as refused and tie it to its message.
fn invalid_attributes(
  model: Model,
  form: FormId,
  name: String,
) -> List(attribute.Attribute(Message)) {
  case field_error(model, form, name) {
    None -> []
    Some(_) -> [
      attribute.aria_invalid("true"),
      attribute.aria_describedby(error_id(form, name)),
    ]
  }
}

/// `invalid_attributes`, and a handler that clears the message once the input changes.
fn error_attributes(
  model: Model,
  form: FormId,
  name: String,
) -> List(attribute.Attribute(Message)) {
  case field_error(model, form, name) {
    None -> []
    Some(_) -> [
      event.on_input(fn(_) { UserEditedField(form, name) }),
      ..invalid_attributes(model, form, name)
    ]
  }
}

fn view_field_error(
  model: Model,
  form: FormId,
  name: String,
) -> Element(Message) {
  case field_error(model, form, name) {
    None -> none()
    Some(message) ->
      html.small(
        [attribute.class("field-error"), attribute.id(error_id(form, name))],
        [html.text(message)],
      )
  }
}

pub fn model_with_board(board: Board, today: String) -> Model {
  Model(
    ..initial_model(),
    todos: board.todos,
    projects: board.projects,
    revision: board.revision,
    today:,
  )
}

/// The path of the server-sent event stream that pushes boards to the client.
pub const events_path = "/events"

pub const add_todo_path = "/todos/add"

pub const edit_todo_path = "/todos/edit"

pub const toggle_todo_path = "/todos/toggle"

pub const delete_todo_path = "/todos/delete"

pub const move_todo_path = "/todos/move"

pub const add_project_path = "/projects/add"

pub const delete_project_path = "/projects/delete"

pub fn view(model: Model) -> Element(Message) {
  // `is-dragging` is derived from the model rather than toggled on the document element: the drag state already lives here, so the class can never disagree with it. The root also carries the drag's pointer handlers, but only while a drag is active – attached then, they see every move that bubbles up from the list; unattached, ordinary pointer movement dispatches nothing.
  let root_attrs = [
    attribute.classes([
      #("app", True),
      #("is-dragging", option.is_some(model.motion.drag)),
      #("has-project", option.is_some(model.selected_project)),
      #("is-filtered", filters_active(model)),
      #("is-sorted", model.sort_order != ManualOrder),
    ]),
    ..case model.motion.drag {
      None -> []
      Some(_) -> [
        pointer_move_handler(),
        pointer_release_handler("pointerup"),
        pointer_release_handler("pointercancel"),
      ]
    }
  ]
  html.div(root_attrs, [
    html.h1([], [html.text("Gleam Tasks")]),
    case model.error {
      Some(error) -> html.p([attribute.class("error")], [html.text(error)])
      None -> none()
    },
    view_projects(model),
    view_controls(model),
    html.form(
      [
        attribute.class("add-form"),
        attribute.method("post"),
        attribute.action(add_todo_path),
        event.on_submit(UserSubmittedAddForm),
      ],
      [
        html.div([attribute.class("add-form__row")], [
          html.input([
            attribute.type_("text"),
            attribute.name(forms.title_field),
            attribute.placeholder("What needs doing?"),
            attribute.value(typed(
              model,
              AddTaskForm,
              forms.title_field,
              model.draft,
            )),
            event.on_input(UserTypedTitle),
            ..invalid_attributes(model, AddTaskForm, forms.title_field)
          ]),
          html.button(
            [attribute.type_("submit"), attribute.disabled(model.busy)],
            [html.text("Add task")],
          ),
        ]),
        view_field_error(model, AddTaskForm, forms.title_field),
        html.div([attribute.class("add-form__options")], [
          html.label([], [
            html.text("Project "),
            html.select(
              [attribute.name(forms.project_id_field)],
              project_options(model),
            ),
          ]),
          html.label([], [
            html.text("Priority "),
            html.select(
              [attribute.name(forms.priority_field)],
              priority_options(
                shared.priority_or_medium(typed(
                  model,
                  AddTaskForm,
                  forms.priority_field,
                  "",
                )),
              ),
            ),
          ]),
          html.label([], [
            html.text("Due "),
            html.input([
              attribute.type_("date"),
              attribute.name(forms.due_field),
              ..case typed(model, AddTaskForm, forms.due_field, "") {
                "" -> error_attributes(model, AddTaskForm, forms.due_field)
                value -> [
                  attribute.default_value(value),
                  ..error_attributes(model, AddTaskForm, forms.due_field)
                ]
              }
            ]),
            view_field_error(model, AddTaskForm, forms.due_field),
          ]),
          html.label([], [
            html.text("Notes "),
            html.input([
              attribute.type_("text"),
              attribute.name(forms.notes_field),
              attribute.placeholder("Notes (optional)"),
              ..case typed(model, AddTaskForm, forms.notes_field, "") {
                "" -> []
                value -> [attribute.default_value(value)]
              }
            ]),
          ]),
        ]),
      ],
    ),
    case drag_enabled(model) {
      True -> none()
      False ->
        html.p([attribute.class("reorder-hint")], [
          html.text(
            "Select a project and use manual order to drag tasks into place.",
          ),
        ])
    },
    case displayed_todos(model) {
      [] -> html.p([attribute.class("empty")], [html.text(empty_text(model))])
      todos ->
        // Keyed by id so the runtime moves and removes the right DOM nodes when todos come and go mid-animation.
        keyed.ul(
          [attribute.class("todo-list")],
          list.map(todos, fn(entry) {
            let #(task, leaving) = entry
            #(int.to_string(task.id), view_slot(model, task, leaving))
          }),
        )
    },
  ])
}

pub fn filters_active(model: Model) -> Bool {
  string.trim(model.search) != "" || model.status_filter != AllTasks
}

/// Dragging is available only for the stored manual order of a single project with no search term or status filter applied, because the drop index is counted in the shown list.
pub fn drag_enabled(model: Model) -> Bool {
  option.is_some(model.selected_project)
  && model.sort_order == ManualOrder
  && !filters_active(model)
}

pub fn status_filter_from_string(value: String) -> StatusFilter {
  case value {
    "active" -> ActiveTasks
    "completed" -> CompletedTasks
    _ -> AllTasks
  }
}

pub fn sort_order_from_string(value: String) -> SortOrder {
  case value {
    "due" -> DueOrder
    "priority" -> PriorityOrder
    _ -> ManualOrder
  }
}

fn empty_text(model: Model) -> String {
  case model.todos {
    [] -> "No tasks yet. Add one above!"
    _ ->
      case model.selected_project {
        Some(_) ->
          "No tasks in this project match the current search or filter."
        None -> "No tasks match the current search or filter."
      }
  }
}

fn active_count(todos: List(Todo), selected: Option(Int)) -> Int {
  list.count(todos, fn(task) {
    !task.done
    && case selected {
      None -> True
      Some(id) -> task.project_id == id
    }
  })
}

fn project_name(projects: List(Project), id: Int) -> String {
  list.find(projects, fn(project) { project.id == id })
  |> result.map(fn(project) { project.name })
  |> result.unwrap("Unknown project")
}

fn default_project_id(model: Model) -> Int {
  let first =
    list.first(model.projects)
    |> result.map(fn(p) { p.id })
    |> result.unwrap(-1)
  case model.selected_project {
    Some(id) ->
      case list.any(model.projects, fn(project) { project.id == id }) {
        True -> id
        False -> first
      }
    None -> first
  }
}

/// One `<option>` element. Lustre takes plain-string content for options, unlike other elements, so the form lives in this 1 helper.
fn labelled_option(
  value: String,
  selected: Bool,
  label: String,
) -> Element(Message) {
  html.option([attribute.value(value), attribute.selected(selected)], label)
}

fn project_options(model: Model) -> List(Element(Message)) {
  let default =
    typed(model, AddTaskForm, forms.project_id_field, "")
    |> int.parse
    |> result.unwrap(default_project_id(model))
  list.map(model.projects, fn(project) {
    labelled_option(
      int.to_string(project.id),
      project.id == default,
      project.name,
    )
  })
}

fn priority_label(priority: Priority) -> String {
  case priority {
    Low -> "Low"
    Medium -> "Medium"
    High -> "High"
  }
}

fn priority_options(selected: Priority) -> List(Element(Message)) {
  list.map([Low, Medium, High], fn(priority) {
    // A default, so that a later render does not undo what was picked.
    html.option(
      [
        attribute.value(shared.priority_to_string(priority)),
        attribute.default_selected(priority == selected),
      ],
      priority_label(priority),
    )
  })
}

fn view_projects(model: Model) -> Element(Message) {
  let tab = fn(label: String, selected: Option(Int)) {
    html.button(
      [
        attribute.type_("button"),
        attribute.class("project-tab"),
        attribute.classes([
          #("project-tab--selected", model.selected_project == selected),
        ]),
        attribute.aria_pressed(case model.selected_project == selected {
          True -> "true"
          False -> "false"
        }),
        attribute.disabled(model.busy),
        event.on_click(UserSelectedProject(selected)),
      ],
      [html.text(label)],
    )
  }

  let all_label =
    "All tasks (" <> int.to_string(active_count(model.todos, None)) <> ")"
  let tabs =
    list.map(model.projects, fn(project) {
      tab(
        project.name
          <> " ("
          <> int.to_string(active_count(model.todos, Some(project.id)))
          <> ")",
        Some(project.id),
      )
    })

  let delete_form = case
    model.selected_project,
    list.length(model.projects) > 1
  {
    Some(id), True ->
      html.form(
        [
          attribute.class("project-delete"),
          attribute.method("post"),
          attribute.action(delete_project_path),
          event.on_submit(UserSubmittedDeleteProjectForm),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name(forms.id_field),
            attribute.value(int.to_string(id)),
          ]),
          html.button(
            [
              attribute.type_("submit"),
              attribute.class("project-delete__button"),
              attribute.disabled(model.busy),
            ],
            [html.text("Delete project")],
          ),
        ],
      )
    _, _ -> none()
  }

  html.section([attribute.class("projects"), attribute.aria_label("Projects")], [
    html.div([attribute.class("project-tabs")], [tab(all_label, None), ..tabs]),
    delete_form,
    html.form(
      [
        attribute.class("project-add"),
        attribute.method("post"),
        attribute.action(add_project_path),
        event.on_submit(UserSubmittedAddProjectForm),
      ],
      [
        html.input([
          attribute.type_("text"),
          attribute.name(forms.name_field),
          attribute.placeholder("New project name"),
          attribute.aria_label("New project name"),
          ..error_attributes(model, AddProjectForm, forms.name_field)
        ]),
        html.button(
          [attribute.type_("submit"), attribute.disabled(model.busy)],
          [html.text("Add project")],
        ),
        view_field_error(model, AddProjectForm, forms.name_field),
      ],
    ),
  ])
}

fn view_controls(model: Model) -> Element(Message) {
  html.div([attribute.class("controls")], [
    html.input([
      attribute.type_("text"),
      attribute.class("controls__search"),
      attribute.placeholder("Search tasks"),
      attribute.aria_label("Search tasks"),
      attribute.value(model.search),
      event.on_input(UserTypedSearch),
    ]),
    html.label([attribute.class("controls__field")], [
      html.text("Status "),
      html.select([event.on_change(UserChangedStatusFilter)], [
        labelled_option("all", model.status_filter == AllTasks, "All"),
        labelled_option("active", model.status_filter == ActiveTasks, "Active"),
        labelled_option(
          "completed",
          model.status_filter == CompletedTasks,
          "Completed",
        ),
      ]),
    ]),
    html.label([attribute.class("controls__field")], [
      html.text("Sort "),
      html.select([event.on_change(UserChangedSortOrder)], [
        labelled_option(
          "manual",
          model.sort_order == ManualOrder,
          "Manual order",
        ),
        labelled_option("due", model.sort_order == DueOrder, "Due date"),
        labelled_option(
          "priority",
          model.sort_order == PriorityOrder,
          "Priority",
        ),
      ]),
    ]),
  ])
}

fn task_matches(model: Model, task: Todo) -> Bool {
  let in_project = case model.selected_project {
    None -> True
    Some(id) -> task.project_id == id
  }
  let matches_status = case model.status_filter {
    AllTasks -> True
    ActiveTasks -> !task.done
    CompletedTasks -> task.done
  }
  let query = string.lowercase(string.trim(model.search))
  let matches_search =
    query == ""
    || string.contains(string.lowercase(task.title), query)
    || string.contains(string.lowercase(task.notes), query)
  in_project && matches_status && matches_search
}

fn compare_due(a: Todo, b: Todo) -> order.Order {
  case a.due, b.due {
    Some(x), Some(y) -> string.compare(x, y)
    Some(_), None -> Lt
    None, Some(_) -> Gt
    None, None -> Eq
  }
}

fn priority_rank(priority: Priority) -> Int {
  case priority {
    High -> 0
    Medium -> 1
    Low -> 2
  }
}

fn sorted_entries(
  entries: List(#(Todo, Bool)),
  compare: fn(#(Todo, Bool), #(Todo, Bool)) -> order.Order,
) -> List(#(Todo, Bool)) {
  entries
  |> list.index_map(fn(entry, index) { #(index, entry) })
  |> list.sort(fn(a, b) {
    case compare(a.1, b.1) {
      Eq -> int.compare(a.0, b.0)
      other -> other
    }
  })
  |> list.map(fn(pair) { pair.1 })
}

/// The live todos with any still-animating deleted ones spliced back in where they were, each flagged with whether it is leaving, then filtered by project, search, and status, then sorted if a non-manual order is selected.
fn displayed_todos(model: Model) -> List(#(Todo, Bool)) {
  let live = list.map(model.todos, fn(task) { #(task, False) })
  let with_leaving =
    model.motion.leaving
    |> list.sort(fn(a, b) { int.compare(a.0, b.0) })
    |> list.fold(live, fn(acc, entry) {
      let #(index, task) = entry
      let #(before, after) = list.split(acc, index)
      list.flatten([before, [#(task, True)], after])
    })
  let filtered =
    list.filter(with_leaving, fn(entry) { task_matches(model, entry.0) })
  case model.sort_order {
    ManualOrder -> filtered
    DueOrder -> sorted_entries(filtered, fn(a, b) { compare_due(a.0, b.0) })
    PriorityOrder ->
      sorted_entries(filtered, fn(a, b) {
        case
          int.compare(priority_rank(a.0.priority), priority_rank(b.0.priority))
        {
          Eq -> compare_due(a.0, b.0)
          other -> other
        }
      })
  }
}

/// Each todo sits in a slot whose height, opacity and scale follow its spring. Height collapses through a one-row grid whose track goes from `0fr` to `1fr`, which animates the auto height without measuring the DOM. Opacity and height clamp to the 0-1 range; scale and lift use the raw position so the spring's overshoot reads as a small bounce.
fn view_slot(model: Model, task: Todo, leaving: Bool) -> Element(Message) {
  let motion_style = case dict.get(model.motion.springs, task.id) {
    Error(_) -> []
    Ok(spring) -> {
      let p = spring.position
      let shown = float.clamp(p, min: 0.0, max: 1.0)
      [
        attribute.style("--rows", float.to_string(shown) <> "fr"),
        attribute.style("--opacity", float.to_string(shown)),
        attribute.style(
          "--scale",
          float.to_string(0.94 +. 0.06 *. float.max(p, 0.0)),
        ),
        attribute.style(
          "--lift",
          float.to_string({ 1.0 -. p } *. -10.0) <> "px",
        ),
      ]
    }
  }

  // The dragged todo follows the pointer 1:1; everything else rides its shift spring. The transform sits on the slot itself, since the slot clips its own contents.
  let #(dragging, offset) = case model.motion.drag {
    Some(drag) if drag.id == task.id -> #(True, drag.current_y -. drag.start_y)
    _ -> #(
      False,
      dict.get(model.motion.shifts, task.id)
        |> result.map(fn(s) { s.position })
        |> result.unwrap(0.0),
    )
  }
  let shift_style = case offset == 0.0 {
    True -> []
    False -> [attribute.style("--shift", float.to_string(offset) <> "px")]
  }

  html.li(
    [
      attribute.class("todo-slot"),
      attribute.classes([#("todo-slot--dragging", dragging)]),
      attribute.data("id", int.to_string(task.id)),
      attribute.aria_hidden(leaving),
      ..list.append(motion_style, shift_style)
    ],
    // The unpadded inner box is what the grid track squeezes; the card's own padding, border and margin couldn't shrink below their fixed size.
    [
      html.div([attribute.class("todo-slot__inner")], [
        view_todo(
          model,
          model.busy || leaving,
          task,
          project_position(model.todos, task),
        ),
      ]),
    ],
  )
}

/// The drag handle. Pointer drags reorder freely; ArrowUp/ArrowDown on the focused handle move one place, so reordering works from the keyboard too. Without JavaScript it does nothing.
fn view_handle(busy: Bool, task: Todo) -> Element(Message) {
  let on_press =
    event.advanced("pointerdown", {
      use button <- decode.field("button", decode.int)
      use y <- decode.field("clientY", number_decoder())
      case button, busy {
        0, False ->
          decode.success(event.handler(
            UserPressedHandle(task.id, y),
            prevent_default: True,
            stop_propagation: False,
          ))
        _, _ -> decode.failure(event.handler(PointerReleased, False, False), "")
      }
    })

  let on_key =
    event.advanced("keydown", {
      use key <- decode.field("key", decode.string)
      case key, busy {
        "ArrowUp", False ->
          decode.success(event.handler(
            UserNudgedHandle(task.id, -1),
            prevent_default: True,
            stop_propagation: False,
          ))
        "ArrowDown", False ->
          decode.success(event.handler(
            UserNudgedHandle(task.id, 1),
            prevent_default: True,
            stop_propagation: False,
          ))
        _, _ -> decode.failure(event.handler(PointerReleased, False, False), "")
      }
    })

  html.button(
    [
      attribute.type_("button"),
      attribute.class("todo__handle"),
      attribute.aria_label("Reorder “" <> task.title <> "” (arrow keys)"),
      on_press,
      on_key,
    ],
    [
      // Six-dot grip.
      html.span([attribute.attribute("aria-hidden", "true")], [
        html.text("⠿"),
      ]),
    ],
  )
}

/// Pointer movement while dragging, reported to the root so moves anywhere over the app – not just over the handle – move the dragged todo. A move with no button held means the release happened outside the app, so it ends the drag rather than moving anything.
fn pointer_move_handler() -> attribute.Attribute(Message) {
  event.advanced("pointermove", {
    use y <- decode.field("clientY", number_decoder())
    use buttons <- decode.field("buttons", decode.int)
    decode.success(event.handler(
      case buttons {
        0 -> PointerReleased
        _ -> PointerMoved(y)
      },
      prevent_default: False,
      stop_propagation: False,
    ))
  })
}

fn pointer_release_handler(name: String) -> attribute.Attribute(Message) {
  event.advanced(
    name,
    decode.success(event.handler(
      PointerReleased,
      prevent_default: False,
      stop_propagation: False,
    )),
  )
}

/// Pointer coordinates are integers in some browsers and fractional in others; on JavaScript both are just numbers, but the decoder must accept either.
fn number_decoder() -> Decoder(Float) {
  decode.one_of(decode.float, [decode.map(decode.int, int.to_float)])
}

/// A todo's index among the live todos and how many there are; a leaving todo gets `None`.
fn position(todos: List(Todo), id: Int) -> Option(#(Int, Int)) {
  todos
  |> list.index_map(fn(task, index) { #(task.id, index) })
  |> list.key_find(id)
  |> result.map(fn(index) { #(index, list.length(todos)) })
  |> option.from_result
}

/// A todo's index within its own project and how many todos that project has, which is the index the move endpoint expects.
fn project_position(todos: List(Todo), task: Todo) -> Option(#(Int, Int)) {
  position(shared.todos_in_project(todos, task.project_id), task.id)
}

/// Up/down buttons: the reordering path for browsers without JavaScript, and for JavaScript browsers where dragging is unavailable (see the stylesheet). Each is a submit button whose own name/value supplies the target index, so one form serves both directions; with JavaScript `on_submit` intercepts the post exactly as the other forms do.
fn view_move_buttons(
  busy: Bool,
  task: Todo,
  position: Option(#(Int, Int)),
) -> Element(Message) {
  let #(index, count) = option.unwrap(position, #(0, 0))
  let button = fn(label, symbol, target, enabled) {
    html.button(
      [
        attribute.type_("submit"),
        attribute.name(forms.index_field),
        attribute.value(int.to_string(target)),
        attribute.aria_label(label <> " “" <> task.title <> "”"),
        attribute.disabled(busy || !enabled),
      ],
      [html.text(symbol)],
    )
  }

  html.form(
    [
      attribute.class("todo__move"),
      attribute.method("post"),
      attribute.action(move_todo_path),
      event.on_submit(UserSubmittedMoveForm),
    ],
    [
      html.input([
        attribute.type_("hidden"),
        attribute.name(forms.id_field),
        attribute.value(int.to_string(task.id)),
      ]),
      button("Move up", "▲", index - 1, option.is_some(position) && index > 0),
      button(
        "Move down",
        "▼",
        index + 1,
        option.is_some(position) && index < count - 1,
      ),
    ],
  )
}

fn priority_class(priority: Priority) -> String {
  case priority {
    Low -> "todo--priority-low"
    Medium -> "todo--priority-medium"
    High -> "todo--priority-high"
  }
}

fn is_overdue(task: Todo, today: String) -> Bool {
  !task.done
  && today != ""
  && case task.due {
    Some(due) -> string.compare(due, today) == Lt
    None -> False
  }
}

fn view_edit_form(model: Model, busy: Bool, task: Todo) -> Element(Message) {
  let form = EditTaskForm(task.id)
  // A refused edit is rendered open, so that its message can be seen.
  let open = case model.field_errors {
    Some(refused) if refused.form == form -> [attribute.attribute("open", "")]
    _ -> []
  }
  html.details([attribute.class("todo__edit"), ..open], [
    html.summary([], [html.text("Edit")]),
    html.form(
      [
        attribute.class("todo__edit-form"),
        attribute.method("post"),
        attribute.action(edit_todo_path),
        event.on_submit(UserSubmittedEditForm),
      ],
      [
        html.input([
          attribute.type_("hidden"),
          attribute.name(forms.id_field),
          attribute.value(int.to_string(task.id)),
        ]),
        html.input([
          attribute.type_("text"),
          attribute.name(forms.title_field),
          attribute.default_value(typed(
            model,
            form,
            forms.title_field,
            task.title,
          )),
          attribute.aria_label("Title for “" <> task.title <> "”"),
          attribute.disabled(busy),
          ..error_attributes(model, form, forms.title_field)
        ]),
        view_field_error(model, form, forms.title_field),
        // Not `html.textarea`, which controls the value, so that a later render would undo what was typed.
        element.element(
          "textarea",
          [
            attribute.name(forms.notes_field),
            attribute.rows(3),
            attribute.placeholder("Notes (optional)"),
            attribute.disabled(busy),
          ],
          [element.text(typed(model, form, forms.notes_field, task.notes))],
        ),
        html.label([], [
          html.text("Priority "),
          html.select(
            [attribute.name(forms.priority_field), attribute.disabled(busy)],
            priority_options(
              shared.priority_or_medium(typed(
                model,
                form,
                forms.priority_field,
                shared.priority_to_string(task.priority),
              )),
            ),
          ),
        ]),
        html.label([], [
          html.text("Due "),
          html.input([
            attribute.type_("date"),
            attribute.name(forms.due_field),
            attribute.default_value(typed(
              model,
              form,
              forms.due_field,
              option.unwrap(task.due, ""),
            )),
            attribute.disabled(busy),
            ..error_attributes(model, form, forms.due_field)
          ]),
          view_field_error(model, form, forms.due_field),
        ]),
        html.button([attribute.type_("submit"), attribute.disabled(busy)], [
          html.text("Save"),
        ]),
      ],
    ),
  ])
}

fn view_todo(
  model: Model,
  busy: Bool,
  task: Todo,
  position: Option(#(Int, Int)),
) -> Element(Message) {
  let item_class = case task.done {
    True -> "todo todo--done " <> priority_class(task.priority)
    False -> "todo " <> priority_class(task.priority)
  }
  let toggle_label = case task.done {
    True -> "Undo"
    False -> "Done"
  }
  let notes = case string.trim(task.notes) {
    "" -> none()
    text -> html.p([attribute.class("todo__notes")], [html.text(text)])
  }
  let due_badge = case task.due {
    Some(due) ->
      html.span(
        [
          attribute.class("todo__badge"),
          attribute.classes([
            #("todo__badge--overdue", is_overdue(task, model.today)),
          ]),
        ],
        [
          html.text(case is_overdue(task, model.today) {
            True -> "Overdue " <> due
            False -> "Due " <> due
          }),
        ],
      )
    None -> none()
  }
  let project_badge = case model.selected_project {
    Some(_) -> none()
    None ->
      html.span([attribute.class("todo__badge")], [
        html.text(project_name(model.projects, task.project_id)),
      ])
  }

  html.div([attribute.class(item_class)], [
    view_handle(busy, task),
    view_move_buttons(busy, task, position),
    html.div([attribute.class("todo__main")], [
      html.span([attribute.class("todo__title")], [
        html.text(task.title),
      ]),
      notes,
      html.div([attribute.class("todo__meta")], [
        html.span([attribute.class("todo__badge todo__badge--priority")], [
          html.text(priority_label(task.priority) <> " priority"),
        ]),
        due_badge,
        project_badge,
      ]),
      view_edit_form(model, busy, task),
    ]),
    html.div([attribute.class("todo__actions")], [
      html.form(
        [
          attribute.method("post"),
          attribute.action(toggle_todo_path),
          event.on_submit(UserSubmittedToggleForm),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name(forms.id_field),
            attribute.value(int.to_string(task.id)),
          ]),
          html.button([attribute.type_("submit"), attribute.disabled(busy)], [
            html.text(toggle_label),
          ]),
        ],
      ),
      html.form(
        [
          attribute.method("post"),
          attribute.action(delete_todo_path),
          event.on_submit(UserSubmittedDeleteForm),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name(forms.id_field),
            attribute.value(int.to_string(task.id)),
          ]),
          html.button(
            [
              attribute.type_("submit"),
              attribute.class("todo__delete"),
              attribute.disabled(busy),
            ],
            [html.text("Delete")],
          ),
        ],
      ),
    ]),
  ])
}

pub fn model_to_json(model: Model) -> Json {
  json.object([
    #("version", json.int(3)),
    #("field_errors", json.nullable(model.field_errors, form_errors_to_json)),
    #("revision", json.int(model.revision)),
    #("todos", json.array(model.todos, shared.todo_to_json)),
    #("projects", json.array(model.projects, shared.project_to_json)),
    #("today", json.string(model.today)),
    #("draft", json.string(model.draft)),
    #("busy", json.bool(model.busy)),
    #("error", json.nullable(model.error, json.string)),
  ])
}

fn pairs_to_json(pairs: List(#(String, String))) -> Json {
  json.array(pairs, fn(pair) { json.array([pair.0, pair.1], json.string) })
}

fn pairs_decoder() -> Decoder(List(#(String, String))) {
  decode.list({
    use name <- decode.field(0, decode.string)
    use value <- decode.field(1, decode.string)
    decode.success(#(name, value))
  })
}

fn form_errors_to_json(refused: FormErrors) -> Json {
  let #(form, id) = case refused.form {
    AddTaskForm -> #("add_task", 0)
    EditTaskForm(id) -> #("edit_task", id)
    AddProjectForm -> #("add_project", 0)
  }
  json.object([
    #("form", json.string(form)),
    #("id", json.int(id)),
    #("values", pairs_to_json(refused.values)),
    #("errors", pairs_to_json(refused.errors)),
  ])
}

fn form_errors_decoder() -> Decoder(FormErrors) {
  use name <- decode.field("form", decode.string)
  use id <- decode.field("id", decode.int)
  use values <- decode.field("values", pairs_decoder())
  use errors <- decode.field("errors", pairs_decoder())
  let decoded = fn(form) { decode.success(FormErrors(form:, values:, errors:)) }
  case name {
    "add_task" -> decoded(AddTaskForm)
    "edit_task" -> decoded(EditTaskForm(id))
    "add_project" -> decoded(AddProjectForm)
    _ -> decode.failure(FormErrors(AddTaskForm, [], []), "FormId")
  }
}

pub fn model_decoder() -> Decoder(Model) {
  use version <- decode.field("version", decode.int)
  case version {
    3 -> {
      use field_errors <- decode.field(
        "field_errors",
        decode.optional(form_errors_decoder()),
      )
      use revision <- decode.field("revision", decode.int)
      use todos <- decode.field("todos", decode.list(shared.todo_decoder()))
      use projects <- decode.field(
        "projects",
        decode.list(shared.project_decoder()),
      )
      use today <- decode.field("today", decode.string)
      use draft <- decode.field("draft", decode.string)
      use busy <- decode.field("busy", decode.bool)
      use error <- decode.field("error", decode.optional(decode.string))
      decode.success(Model(
        todos:,
        projects:,
        revision:,
        latest: None,
        today:,
        draft:,
        busy:,
        error:,
        field_errors:,
        selected_project: None,
        search: "",
        status_filter: AllTasks,
        sort_order: ManualOrder,
        motion: no_motion(),
      ))
    }
    _ -> decode.failure(initial_model(), "Model version")
  }
}
