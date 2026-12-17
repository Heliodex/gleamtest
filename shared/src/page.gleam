//// The universal half of the page: model, messages and view. This module is rendered by the server (Erlang) into the initial HTML and hydrated by the client (JavaScript), so it must stay free of target-specific code — the update loop's effects live in the client.

import gleam/dynamic/decode.{type Decoder}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import lustre/attribute
import lustre/element.{type Element, none}
import lustre/element/html
import lustre/event
import shared.{type RpcError, type Todo, type TodoList}

pub type Model {
  Model(todos: List(Todo), draft: String, busy: Bool, error: Option(String))
}

pub type Message {
  UserTypedTitle(String)
  // Form submissions carry their fields as name/value pairs on both paths: with JavaScript `on_submit` supplies them from `FormData`, without it the browser posts them url-encoded and the server parses the same shape.
  UserSubmittedAddForm(List(#(String, String)))
  UserSubmittedToggleForm(List(#(String, String)))
  UserSubmittedDeleteForm(List(#(String, String)))
  TodoListReturned(Result(TodoList, RpcError))
}

/// The model both sides agree on when there is nothing server-side to show: the server renders `view(model_with_todos(todos))` from its store, serialises that model into the page, and the client hydrates from the JSON.
pub fn initial_model() -> Model {
  Model(todos: [], draft: "", busy: False, error: None)
}

pub fn model_with_todos(todos: List(Todo)) -> Model {
  Model(..initial_model(), todos:)
}

/// Read an integer field out of submitted form data, falling back when it's missing or not an integer — form data is untrusted input on both paths.
pub fn field_int(
  fields: List(#(String, String)),
  name: String,
  fallback: Int,
) -> Int {
  case list.key_find(fields, name) {
    Ok(value) ->
      case int.parse(value) {
        Ok(parsed) -> parsed
        Error(_) -> fallback
      }
    Error(_) -> fallback
  }
}

/// Read a string field out of submitted form data, falling back to `""`.
pub fn field_string(fields: List(#(String, String)), name: String) -> String {
  list.key_find(fields, name) |> result.unwrap("")
}

pub fn view(model: Model) -> Element(Message) {
  html.div([attribute.class("app")], [
    html.h1([], [html.text("Gleam Tasks")]),
    case model.error {
      Some(error) -> html.p([attribute.class("error")], [html.text(error)])
      None -> none()
    },
    html.form(
      [
        attribute.class("add-form"),
        attribute.method("post"),
        attribute.action("/todos/add"),
        event.on_submit(UserSubmittedAddForm),
      ],
      [
        html.input([
          attribute.type_("text"),
          attribute.name("title"),
          attribute.placeholder("What needs doing?"),
          attribute.value(model.draft),
          event.on_input(UserTypedTitle),
        ]),
        html.button(
          [attribute.type_("submit"), attribute.disabled(model.busy)],
          [html.text("Add")],
        ),
      ],
    ),
    case model.todos {
      [] ->
        html.p([attribute.class("empty")], [
          html.text("No tasks yet. Add one above!"),
        ])
      todos ->
        html.ul(
          [attribute.class("todo-list")],
          list.map(todos, view_todo(model.busy, _)),
        )
    },
  ])
}

fn view_todo(busy: Bool, task: Todo) -> Element(Message) {
  let item_class = case task.done {
    True -> "todo todo--done"
    False -> "todo"
  }
  let toggle_label = case task.done {
    True -> "Undo"
    False -> "Done"
  }

  html.li([attribute.class(item_class)], [
    html.span([attribute.class("todo__title")], [
      html.text(task.title),
    ]),
    html.div([attribute.class("todo__actions")], [
      html.form(
        [
          attribute.method("post"),
          attribute.action("/todos/toggle"),
          event.on_submit(UserSubmittedToggleForm),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name("id"),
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
          attribute.action("/todos/delete"),
          event.on_submit(UserSubmittedDeleteForm),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name("id"),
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
    #("todos", json.array(model.todos, shared.todo_to_json)),
    #("draft", json.string(model.draft)),
    #("busy", json.bool(model.busy)),
    #("error", json.nullable(model.error, json.string)),
  ])
}

pub fn model_decoder() -> Decoder(Model) {
  use todos <- decode.field("todos", decode.list(shared.todo_decoder()))
  use draft <- decode.field("draft", decode.string)
  use busy <- decode.field("busy", decode.bool)
  use error <- decode.field("error", decode.optional(decode.string))
  decode.success(Model(todos:, draft:, busy:, error:))
}
