//// Types and wire codecs shared by the client (JavaScript) and the server (Erlang).
////
//// This module must stay target-agnostic: it is compiled to JavaScript for the client and to Erlang for the server. Anything that only exists on one target (fetch, mist) lives in that side's package.

import gleam/dynamic/decode.{type Decoder}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

/// A remote function: the Gleam analogue of `goweb`'s `RemoteFunc[ReqType, ResType]`.
///
/// The type parameters tie a request type to its response type, and the codec functions/decoder are bundled with the endpoint, so the client and the server cannot disagree about what goes over the wire without a compile error on one side or the other. Decoding with the bundled decoder also replaces `goweb`'s `Validate()` – a payload of the wrong shape is rejected before the callback ever sees it.
pub type RemoteFunc(req, res) {
  RemoteFunc(name: String, request: Codec(req), response: Codec(res))
}

/// Errors from a remote call, shared so result messages carrying them can be defined alongside the universal view (see the `page` module).
pub type RpcError {
  NetworkError(String)
  BadStatus(Int, String)
  DecodeError(String)
}

/// An encoder/decoder pair for one type, bundled so the two halves can never disagree about the wire shape. The combinators below build codecs for the common 1-field shapes, which covers most RPC payloads in 1 line each; genuinely rich records (like `Todo`) still write their pair out by hand.
pub type Codec(a) {
  Codec(to_json: fn(a) -> Json, decoder: Decoder(a))
}

/// Codec for a record wrapping a single string field.
pub fn string_field_codec(
  name: String,
  get: fn(a) -> String,
  make: fn(String) -> a,
) -> Codec(a) {
  Codec(
    to_json: fn(value) { json.object([#(name, json.string(get(value)))]) },
    decoder: {
      use field <- decode.field(name, decode.string)
      decode.success(make(field))
    },
  )
}

/// Codec for a record wrapping a single int field.
pub fn int_field_codec(
  name: String,
  get: fn(a) -> Int,
  make: fn(Int) -> a,
) -> Codec(a) {
  Codec(
    to_json: fn(value) { json.object([#(name, json.int(get(value)))]) },
    decoder: {
      use field <- decode.field(name, decode.int)
      decode.success(make(field))
    },
  )
}

/// Codec for a record wrapping a single list field, reusing an item codec.
pub fn list_field_codec(
  name: String,
  item: Codec(a),
  get: fn(b) -> List(a),
  make: fn(List(a)) -> b,
) -> Codec(b) {
  Codec(
    to_json: fn(value) {
      json.object([#(name, json.array(get(value), item.to_json))])
    },
    decoder: {
      use field <- decode.field(name, decode.list(item.decoder))
      decode.success(make(field))
    },
  )
}

/// Codec for a record with no fields, encoding as `{}`.
pub fn empty_codec(make: a) -> Codec(a) {
  Codec(to_json: fn(_) { json.object([]) }, decoder: decode.success(make))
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

/// Validate a due date in `YYYY-MM-DD` form, including the leap-year rule for February. The string form is used so that the value can be compared lexicographically and can cross the wire unchanged.
pub fn valid_due_date(value: String) -> Bool {
  case string.split(value, "-") {
    [year_text, month_text, day_text] ->
      case int.parse(year_text), int.parse(month_text), int.parse(day_text) {
        Ok(year), Ok(month), Ok(day) ->
          year >= 1
          && month >= 1
          && month <= 12
          && day >= 1
          && day <= days_in_month(year, month)
          && string.length(year_text) == 4
          && string.length(month_text) == 2
          && string.length(day_text) == 2
        _, _, _ -> False
      }
    _ -> False
  }
}

fn divisible_by(value: Int, divisor: Int) -> Bool {
  result.unwrap(int.remainder(value, divisor), 1) == 0
}

fn is_leap_year(year: Int) -> Bool {
  divisible_by(year, 4)
  && { !divisible_by(year, 100) || divisible_by(year, 400) }
}

fn days_in_month(year: Int, month: Int) -> Int {
  case month {
    2 ->
      case is_leap_year(year) {
        True -> 29
        False -> 28
      }
    4 | 6 | 9 | 11 -> 30
    _ -> 31
  }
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

/// A complete snapshot of the board. Every mutation returns the whole snapshot, so clients can replace their model wholesale instead of reconciling deltas.
pub type Board {
  Board(todos: List(Todo), projects: List(Project))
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
  ])
}

pub fn board_decoder() -> Decoder(Board) {
  use todos <- decode.field("todos", decode.list(todo_decoder()))
  use projects <- decode.field("projects", decode.list(project_decoder()))
  decode.success(Board(todos:, projects:))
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
