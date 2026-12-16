//// Types and wire codecs shared by the client (JavaScript) and the server (Erlang).
////
//// This module must stay target-agnostic: it is compiled to JavaScript for the client and to Erlang for the server. Anything that only exists on one target (fetch, mist) lives in that side's package.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}

/// A remote function: the Gleam analogue of `goweb`'s `RemoteFunc[ReqType, ResType]`.
///
/// The type parameters tie a request type to its response type, and the codec functions/decoder are bundled with the endpoint, so the client and the server cannot disagree about what goes over the wire without a compile error on one side or the other. Decoding with the bundled decoder also replaces `goweb`'s `Validate()` — a payload of the wrong shape is rejected before the callback ever sees it.
pub type RemoteFunc(req, res) {
  RemoteFunc(name: String, request: Codec(req), response: Codec(res))
}

/// Errors from a remote call, shared so result messages carrying them can be defined alongside the universal view (see the `page` module).
pub type RpcError {
  NetworkError(String)
  BadStatus(Int, String)
  DecodeError(String)
}

/// An encoder/decoder pair for one type, bundled so the two halves can never disagree about the wire shape. The combinators below build codecs for the common one-field shapes, which covers most RPC payloads in one line each; genuinely rich records (like `Todo`) still write their pair out by hand.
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

pub fn todo_codec() -> Codec(Todo) {
  Codec(to_json: todo_to_json, decoder: todo_decoder())
}

pub fn todo_list_codec() -> Codec(TodoList) {
  list_field_codec(
    "todos",
    todo_codec(),
    fn(list: TodoList) { list.todos },
    TodoList,
  )
}

/// The four endpoints the task app needs. With the combinators above, each endpoint is now just its name plus one codec expression per side — a new one-field request type costs a type definition and one line here.
pub fn list_todos_func() -> RemoteFunc(ListTodosRequest, TodoList) {
  RemoteFunc(
    name: "ListTodos",
    request: empty_codec(ListTodosRequest),
    response: todo_list_codec(),
  )
}

pub fn add_todo_func() -> RemoteFunc(AddTodoRequest, TodoList) {
  RemoteFunc(
    name: "AddTodo",
    request: string_field_codec(
      "title",
      fn(req: AddTodoRequest) { req.title },
      AddTodoRequest,
    ),
    response: todo_list_codec(),
  )
}

pub fn toggle_todo_func() -> RemoteFunc(ToggleTodoRequest, TodoList) {
  RemoteFunc(
    name: "ToggleTodo",
    request: int_field_codec(
      "id",
      fn(req: ToggleTodoRequest) { req.id },
      ToggleTodoRequest,
    ),
    response: todo_list_codec(),
  )
}

pub fn delete_todo_func() -> RemoteFunc(DeleteTodoRequest, TodoList) {
  RemoteFunc(
    name: "DeleteTodo",
    request: int_field_codec(
      "id",
      fn(req: DeleteTodoRequest) { req.id },
      DeleteTodoRequest,
    ),
    response: todo_list_codec(),
  )
}
