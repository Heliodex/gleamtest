import gleam/dynamic/decode.{type Decoder}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import remote.{
  type Codec, type RemoteFunc, Codec, RemoteFunc, empty_codec, int_field_codec,
  string_field_codec,
}

// TODOS -----------------------------------------------------------------------

/// The urgency of a task, ordered from `Low` to `High`.
pub type Priority {
  Low
  Medium
  High
}

pub fn priority_to_string(priority: Priority) -> String {
  case priority {
    Low -> "low"
    Medium -> "medium"
    High -> "high"
  }
}

/// Parse a priority from its wire and form spelling. Any other value is rejected, so a mistyped payload cannot reach a callback.
pub fn priority_from_string(value: String) -> Result(Priority, Nil) {
  case string.trim(value) {
    "low" -> Ok(Low)
    "medium" -> Ok(Medium)
    "high" -> Ok(High)
    _ -> Error(Nil)
  }
}

/// Parse a form priority, falling back to `Medium` for a missing or mistyped value, because form data is untrusted input on both paths.
pub fn priority_or_medium(value: String) -> Priority {
  result.unwrap(priority_from_string(value), Medium)
}

pub fn priority_to_json(priority: Priority) -> Json {
  json.string(priority_to_string(priority))
}

pub fn priority_decoder() -> Decoder(Priority) {
  decode.then(decode.string, fn(value) {
    case priority_from_string(value) {
      Ok(priority) -> decode.success(priority)
      Error(_) -> decode.failure(Medium, "Priority")
    }
  })
}

/// The integer spelling used by the SQLite `priority` column.
pub fn priority_to_int(priority: Priority) -> Int {
  case priority {
    Low -> 0
    Medium -> 1
    High -> 2
  }
}

/// Convert a stored integer back to a priority. Unknown values fall back to `Medium`, because a database check constraint already restricts the stored range.
pub fn priority_from_int(value: Int) -> Priority {
  case value {
    0 -> Low
    2 -> High
    _ -> Medium
  }
}

/// Validate a due date in `YYYY-MM-DD` form with the calendar rules from `gleam_time`, including the leap-year rule for February. The string form is used so that the value can be compared lexicographically and can cross the wire unchanged.
pub fn valid_due_date(value: String) -> Bool {
  case string.split(value, "-") {
    [year_text, month_text, day_text] ->
      case int.parse(year_text), int.parse(month_text), int.parse(day_text) {
        Ok(year), Ok(month), Ok(day) ->
          string.length(year_text) == 4
          && string.length(month_text) == 2
          && string.length(day_text) == 2
          && case calendar.month_from_int(month) {
            Ok(month_value) ->
              calendar.is_valid_date(calendar.Date(
                year:,
                month: month_value,
                day:,
              ))
            Error(_) -> False
          }
        _, _, _ -> False
      }
    _ -> False
  }
}

/// The current UTC date in `YYYY-MM-DD` form, which the server and the client both compare due dates against.
pub fn today() -> String {
  let #(date, _) =
    timestamp.system_time() |> timestamp.to_calendar(calendar.utc_offset)
  let pad = fn(value, width) {
    int.to_string(value) |> string.pad_start(width, "0")
  }
  pad(date.year, 4)
  <> "-"
  <> pad(calendar.month_to_int(date.month), 2)
  <> "-"
  <> pad(date.day, 2)
}

/// Parse a due-date form field, returning `None` for an empty or invalid value.
pub fn parse_due(value: String) -> Option(String) {
  case valid_due_date(value) {
    True -> Some(value)
    False -> None
  }
}

/// Validate an already parsed due date, returning `None` for an invalid value, because stored and submitted values are both treated as untrusted.
pub fn valid_due(due: Option(String)) -> Option(String) {
  case due {
    Some(value) -> parse_due(value)
    None -> None
  }
}

/// The message for a todo whose title is blank once trimmed. The client, the RPC handler, the store, and the no-JavaScript form all use it, so every path refuses the same input in the same words.
pub const empty_title_message = "Title cannot be empty."

/// The message for a project whose name is blank once trimmed, shared the same way as `empty_title_message`.
pub const empty_project_name_message = "Project name cannot be empty."

/// The message for a due date that is not a real date, such as `2027-02-29`. The form's date input cannot produce one, so this reaches the server only from a hand-written request.
pub const invalid_due_message = "Due date must be a real date."

/// Check the title and due date that add and edit requests share, returning the trimmed title and the due date, or the message that refuses them. A blank title is refused before a bad due date. An absent due date is valid and stays `None`.
pub fn check_todo_fields(
  title: String,
  due: Option(String),
) -> Result(#(String, Option(String)), String) {
  case string.trim(title), due {
    "", _ -> Error(empty_title_message)
    trimmed, None -> Ok(#(trimmed, None))
    trimmed, Some(value) ->
      case valid_due_date(value) {
        True -> Ok(#(trimmed, Some(value)))
        False -> Error(invalid_due_message)
      }
  }
}

/// Check an add-task request, returning it with its title trimmed and its due date checked, or the message that refuses it. Every path that saves a new todo runs this first.
pub fn validate_add_todo(
  request: AddTodoRequest,
) -> Result(AddTodoRequest, String) {
  use #(title, due) <- result.map(check_todo_fields(request.title, request.due))
  AddTodoRequest(..request, title:, due:)
}

/// Check an edit-task request, returning it with its title trimmed and its due date checked, or the message that refuses it. An edit cannot clear a title, so a blank one is refused rather than keeping the old title silently.
pub fn validate_edit_todo(
  request: EditTodoRequest,
) -> Result(EditTodoRequest, String) {
  use #(title, due) <- result.map(check_todo_fields(request.title, request.due))
  EditTodoRequest(..request, title:, due:)
}

/// Check an add-project request, returning it with its name trimmed, or the message for a blank name.
pub fn validate_add_project(
  request: AddProjectRequest,
) -> Result(AddProjectRequest, String) {
  case string.trim(request.name) {
    "" -> Error(empty_project_name_message)
    name -> Ok(AddProjectRequest(name:))
  }
}

/// A named collection of tasks. Deleting a project deletes its tasks.
pub type Project {
  Project(id: Int, name: String)
}

/// One task, owned by the project with `project_id`. The store that owns these lives on the server; clients only ever see snapshots.
pub type Todo {
  Todo(
    id: Int,
    title: String,
    notes: String,
    done: Bool,
    priority: Priority,
    due: Option(String),
    project_id: Int,
  )
}

/// A complete snapshot of the board. The revision rises with every change, so that a client never replaces a board with an older one.
/// Every mutation returns the whole snapshot, so clients can replace their model wholesale instead of reconciling deltas.
pub type Board {
  Board(todos: List(Todo), projects: List(Project), revision: Int)
}

pub type ListTodosRequest {
  ListTodosRequest
}

pub type AddTodoRequest {
  AddTodoRequest(
    title: String,
    project_id: Int,
    priority: Priority,
    due: Option(String),
    notes: String,
  )
}

pub type EditTodoRequest {
  EditTodoRequest(
    id: Int,
    title: String,
    notes: String,
    priority: Priority,
    due: Option(String),
  )
}

pub type ToggleTodoRequest {
  ToggleTodoRequest(id: Int)
}

pub type DeleteTodoRequest {
  DeleteTodoRequest(id: Int)
}

pub type AddProjectRequest {
  AddProjectRequest(name: String)
}

pub type DeleteProjectRequest {
  DeleteProjectRequest(id: Int)
}

/// Move a todo so it ends up at `index` within its project (clamped to the project's bounds).
pub type MoveTodoRequest {
  MoveTodoRequest(id: Int, index: Int)
}

pub fn move_todo_request_codec() -> Codec(MoveTodoRequest) {
  Codec(
    to_json: fn(req: MoveTodoRequest) {
      json.object([#("id", json.int(req.id)), #("index", json.int(req.index))])
    },
    decoder: {
      use id <- decode.field("id", decode.int)
      use index <- decode.field("index", decode.int)
      decode.success(MoveTodoRequest(id:, index:))
    },
  )
}

pub fn todo_to_json(task: Todo) -> Json {
  json.object([
    #("id", json.int(task.id)),
    #("title", json.string(task.title)),
    #("notes", json.string(task.notes)),
    #("done", json.bool(task.done)),
    #("priority", priority_to_json(task.priority)),
    #("due", json.nullable(task.due, json.string)),
    #("project_id", json.int(task.project_id)),
  ])
}

pub fn todo_decoder() -> Decoder(Todo) {
  use id <- decode.field("id", decode.int)
  use title <- decode.field("title", decode.string)
  use notes <- decode.field("notes", decode.string)
  use done <- decode.field("done", decode.bool)
  use priority <- decode.field("priority", priority_decoder())
  use due <- decode.field("due", decode.optional(decode.string))
  use project_id <- decode.field("project_id", decode.int)
  decode.success(Todo(id:, title:, notes:, done:, priority:, due:, project_id:))
}

pub fn todo_codec() -> Codec(Todo) {
  Codec(to_json: todo_to_json, decoder: todo_decoder())
}

pub fn project_to_json(project: Project) -> Json {
  json.object([
    #("id", json.int(project.id)),
    #("name", json.string(project.name)),
  ])
}

pub fn project_decoder() -> Decoder(Project) {
  use id <- decode.field("id", decode.int)
  use name <- decode.field("name", decode.string)
  decode.success(Project(id:, name:))
}

pub fn project_codec() -> Codec(Project) {
  Codec(to_json: project_to_json, decoder: project_decoder())
}

pub fn board_to_json(board: Board) -> Json {
  json.object([
    #("todos", json.array(board.todos, todo_to_json)),
    #("projects", json.array(board.projects, project_to_json)),
    #("revision", json.int(board.revision)),
  ])
}

pub fn board_decoder() -> Decoder(Board) {
  use todos <- decode.field("todos", decode.list(todo_decoder()))
  use projects <- decode.field("projects", decode.list(project_decoder()))
  use revision <- decode.field("revision", decode.int)
  decode.success(Board(todos:, projects:, revision:))
}

pub fn board_codec() -> Codec(Board) {
  Codec(to_json: board_to_json, decoder: board_decoder())
}

fn add_todo_request_codec() -> Codec(AddTodoRequest) {
  Codec(
    to_json: fn(req: AddTodoRequest) {
      json.object([
        #("title", json.string(req.title)),
        #("project_id", json.int(req.project_id)),
        #("priority", priority_to_json(req.priority)),
        #("due", json.nullable(req.due, json.string)),
        #("notes", json.string(req.notes)),
      ])
    },
    decoder: {
      use title <- decode.field("title", decode.string)
      use project_id <- decode.field("project_id", decode.int)
      use priority <- decode.field("priority", priority_decoder())
      use due <- decode.field("due", decode.optional(decode.string))
      use notes <- decode.field("notes", decode.string)
      decode.success(AddTodoRequest(
        title:,
        project_id:,
        priority:,
        due:,
        notes:,
      ))
    },
  )
}

fn edit_todo_request_codec() -> Codec(EditTodoRequest) {
  Codec(
    to_json: fn(req: EditTodoRequest) {
      json.object([
        #("id", json.int(req.id)),
        #("title", json.string(req.title)),
        #("notes", json.string(req.notes)),
        #("priority", priority_to_json(req.priority)),
        #("due", json.nullable(req.due, json.string)),
      ])
    },
    decoder: {
      use id <- decode.field("id", decode.int)
      use title <- decode.field("title", decode.string)
      use notes <- decode.field("notes", decode.string)
      use priority <- decode.field("priority", priority_decoder())
      use due <- decode.field("due", decode.optional(decode.string))
      decode.success(EditTodoRequest(id:, title:, notes:, priority:, due:))
    },
  )
}

/// The 8 endpoints the task app needs. With the combinators above, each endpoint is just a name plus 1 codec expression per side – a new 1-field request type costs a type definition and 1 line here.
pub fn list_todos_func() -> RemoteFunc(ListTodosRequest, Board) {
  RemoteFunc(
    name: "ListTodos",
    request: empty_codec(ListTodosRequest),
    response: board_codec(),
  )
}

pub fn add_todo_func() -> RemoteFunc(AddTodoRequest, Board) {
  RemoteFunc(
    name: "AddTodo",
    request: add_todo_request_codec(),
    response: board_codec(),
  )
}

pub fn edit_todo_func() -> RemoteFunc(EditTodoRequest, Board) {
  RemoteFunc(
    name: "EditTodo",
    request: edit_todo_request_codec(),
    response: board_codec(),
  )
}

pub fn toggle_todo_func() -> RemoteFunc(ToggleTodoRequest, Board) {
  RemoteFunc(
    name: "ToggleTodo",
    request: int_field_codec(
      "id",
      fn(req: ToggleTodoRequest) { req.id },
      ToggleTodoRequest,
    ),
    response: board_codec(),
  )
}

pub fn move_todo_func() -> RemoteFunc(MoveTodoRequest, Board) {
  RemoteFunc(
    name: "MoveTodo",
    request: move_todo_request_codec(),
    response: board_codec(),
  )
}

pub fn add_project_func() -> RemoteFunc(AddProjectRequest, Board) {
  RemoteFunc(
    name: "AddProject",
    request: string_field_codec(
      "name",
      fn(req: AddProjectRequest) { req.name },
      AddProjectRequest,
    ),
    response: board_codec(),
  )
}

pub fn delete_project_func() -> RemoteFunc(DeleteProjectRequest, Board) {
  RemoteFunc(
    name: "DeleteProject",
    request: int_field_codec(
      "id",
      fn(req: DeleteProjectRequest) { req.id },
      DeleteProjectRequest,
    ),
    response: board_codec(),
  )
}

/// Move the item with `id` to position `index`, clamped. Pure and shared, so the client's optimistic reorder and the server's store agree exactly.
pub fn move_todo(todos: List(Todo), id: Int, index: Int) -> List(Todo) {
  case list.find(todos, fn(task) { task.id == id }) {
    Error(_) -> todos
    Ok(task) -> {
      let rest = list.filter(todos, fn(other) { other.id != id })
      let #(before, after) =
        list.split(rest, int.clamp(index, min: 0, max: list.length(rest)))
      list.flatten([before, [task], after])
    }
  }
}

pub fn delete_todo_func() -> RemoteFunc(DeleteTodoRequest, Board) {
  RemoteFunc(
    name: "DeleteTodo",
    request: int_field_codec(
      "id",
      fn(req: DeleteTodoRequest) { req.id },
      DeleteTodoRequest,
    ),
    response: board_codec(),
  )
}

/// The tasks that belong to `project_id`, in list order.
pub fn todos_in_project(todos: List(Todo), project_id: Int) -> List(Todo) {
  list.filter(todos, fn(task) { task.project_id == project_id })
}

/// Move the item with `id` to position `index` within its project, clamped, while the other projects keep their places. Pure and shared, so the client's optimistic reorder and the server's store agree exactly.
pub fn move_todo_in_project(
  todos: List(Todo),
  id: Int,
  index: Int,
) -> List(Todo) {
  case list.find(todos, fn(task) { task.id == id }) {
    Error(_) -> todos
    Ok(task) -> {
      let reordered =
        move_todo(todos_in_project(todos, task.project_id), id, index)
      let #(reversed, _) =
        list.fold(todos, #([], reordered), fn(acc, item) {
          let #(done, pending) = acc
          case item.project_id == task.project_id {
            True ->
              case pending {
                [next, ..rest] -> #([next, ..done], rest)
                [] -> #([item, ..done], pending)
              }
            False -> #([item, ..done], pending)
          }
        })
      list.reverse(reversed)
    }
  }
}
