//// Types and wire codecs shared by the client (JavaScript) and the server (Erlang).
////
//// This module must stay target-agnostic: it is compiled to JavaScript for the client and to Erlang for the server. Anything that only exists on one target (fetch, mist) lives in that side's package.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}

/// A remote function: the Gleam analogue of `goweb`'s `RemoteFunc[ReqType, ResType]`.
///
/// The type parameters tie a request type to its response type, and the codec functions/decoder are bundled with the endpoint, so the client and the server cannot disagree about what goes over the wire without a compile error on one side or the other. Decoding with the bundled decoder also replaces `goweb`'s `Validate()` — a payload of the wrong shape is rejected before the callback ever sees it.
pub type RemoteFunc(req, res) {
  RemoteFunc(
    name: String,
    request_to_json: fn(req) -> Json,
    request_decoder: Decoder(req),
    response_to_json: fn(res) -> Json,
    response_decoder: Decoder(res),
  )
}

/// Errors from a remote call, shared so result messages carrying them can be defined alongside the universal view (see the `page` module).
pub type RpcError {
  NetworkError(String)
  BadStatus(Int, String)
  DecodeError(String)
}

// TODOS -----------------------------------------------------------------------

/// One task. The store that owns these lives on the server; clients only ever see snapshots.
pub type Todo {
  Todo(id: Int, title: String, done: Bool)
}

/// Every mutation returns the whole list, so clients can replace their model wholesale instead of reconciling deltas.
pub type TodoList {
  TodoList(todos: List(Todo))
}

pub type ListTodosRequest {
  ListTodosRequest
}

pub type AddTodoRequest {
  AddTodoRequest(title: String)
}

pub type ToggleTodoRequest {
  ToggleTodoRequest(id: Int)
}

pub type DeleteTodoRequest {
  DeleteTodoRequest(id: Int)
}

pub fn todo_to_json(task: Todo) -> Json {
  json.object([
    #("id", json.int(task.id)),
    #("title", json.string(task.title)),
    #("done", json.bool(task.done)),
  ])
}

pub fn todo_decoder() -> Decoder(Todo) {
  use id <- decode.field("id", decode.int)
  use title <- decode.field("title", decode.string)
  use done <- decode.field("done", decode.bool)
  decode.success(Todo(id:, title:, done:))
}

pub fn todo_list_to_json(list: TodoList) -> Json {
  json.object([#("todos", json.array(list.todos, todo_to_json))])
}

pub fn todo_list_decoder() -> Decoder(TodoList) {
  use todos <- decode.field("todos", decode.list(todo_decoder()))
  decode.success(TodoList(todos:))
}

pub fn list_todos_request_to_json(_req: ListTodosRequest) -> Json {
  json.object([])
}

pub fn list_todos_request_decoder() -> Decoder(ListTodosRequest) {
  decode.success(ListTodosRequest)
}

pub fn add_todo_request_to_json(req: AddTodoRequest) -> Json {
  json.object([#("title", json.string(req.title))])
}

pub fn add_todo_request_decoder() -> Decoder(AddTodoRequest) {
  use title <- decode.field("title", decode.string)
  decode.success(AddTodoRequest(title:))
}

pub fn toggle_todo_request_to_json(req: ToggleTodoRequest) -> Json {
  json.object([#("id", json.int(req.id))])
}

pub fn toggle_todo_request_decoder() -> Decoder(ToggleTodoRequest) {
  use id <- decode.field("id", decode.int)
  decode.success(ToggleTodoRequest(id:))
}

pub fn delete_todo_request_to_json(req: DeleteTodoRequest) -> Json {
  json.object([#("id", json.int(req.id))])
}

pub fn delete_todo_request_decoder() -> Decoder(DeleteTodoRequest) {
  use id <- decode.field("id", decode.int)
  decode.success(DeleteTodoRequest(id:))
}

/// The four endpoints the task app needs. Each is a `RemoteFunc` constructor plus its codecs above — that is the entire per-endpoint cost in `shared`.
pub fn list_todos_func() -> RemoteFunc(ListTodosRequest, TodoList) {
  RemoteFunc(
    name: "ListTodos",
    request_to_json: list_todos_request_to_json,
    request_decoder: list_todos_request_decoder(),
    response_to_json: todo_list_to_json,
    response_decoder: todo_list_decoder(),
  )
}

pub fn add_todo_func() -> RemoteFunc(AddTodoRequest, TodoList) {
  RemoteFunc(
    name: "AddTodo",
    request_to_json: add_todo_request_to_json,
    request_decoder: add_todo_request_decoder(),
    response_to_json: todo_list_to_json,
    response_decoder: todo_list_decoder(),
  )
}

pub fn toggle_todo_func() -> RemoteFunc(ToggleTodoRequest, TodoList) {
  RemoteFunc(
    name: "ToggleTodo",
    request_to_json: toggle_todo_request_to_json,
    request_decoder: toggle_todo_request_decoder(),
    response_to_json: todo_list_to_json,
    response_decoder: todo_list_decoder(),
  )
}

pub fn delete_todo_func() -> RemoteFunc(DeleteTodoRequest, TodoList) {
  RemoteFunc(
    name: "DeleteTodo",
    request_to_json: delete_todo_request_to_json,
    request_decoder: delete_todo_request_decoder(),
    response_to_json: todo_list_to_json,
    response_decoder: todo_list_decoder(),
  )
}
