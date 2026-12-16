import gleam/javascript/promise
import gleam/json
import gleam/option.{None, Some}
import gleam/string
import lustre
import lustre/effect.{type Effect}
import page.{
  type Message, type Model, Model, TodoListReturned, UserSubmittedAddForm,
  UserSubmittedDeleteForm, UserSubmittedToggleForm, UserTypedTitle,
}
import plinth/browser/document
import plinth/browser/element
import rpc_client
import shared.{AddTodoRequest, DeleteTodoRequest, ToggleTodoRequest}

pub fn main() {
  let app = lustre.application(init, update, page.view)
  let assert Ok(_) = lustre.start(app, "#app", initial_model_from_page())

  Nil
}

/// Hydration flags: the server renders the initial model into a `<script id="model">` JSON blob (see `shared/src/page.gleam`), and we decode it back into the exact model the server rendered with. Fall back to `page.initial_model()` if it's missing or malformed.
fn initial_model_from_page() -> Model {
  case document.query_selector("#model") {
    Error(_) -> page.initial_model()
    Ok(script) ->
      case json.parse(element.inner_text(script), page.model_decoder()) {
        Ok(model) -> model
        Error(_) -> page.initial_model()
      }
  }
}

// UPDATE ----------------------------------------------------------------------

fn init(model: Model) -> #(Model, Effect(Message)) {
  #(model, effect.none())
}

fn update(model: Model, message: Message) -> #(Model, Effect(Message)) {
  case message {
    UserTypedTitle(text) -> #(Model(..model, draft: text), effect.none())

    UserSubmittedAddForm(_) ->
      case string.trim(model.draft) {
        "" -> #(
          Model(..model, error: Some("Title cannot be empty.")),
          effect.none(),
        )
        title ->
          case model.busy {
            True -> #(model, effect.none())
            False -> #(Model(..model, busy: True, error: None), call_add(title))
          }
      }

    UserSubmittedToggleForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> #(
          Model(..model, busy: True, error: None),
          call_toggle(page.field_int(fields, "id", -1)),
        )
      }

    UserSubmittedDeleteForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> #(
          Model(..model, busy: True, error: None),
          call_delete(page.field_int(fields, "id", -1)),
        )
      }

    TodoListReturned(Ok(list)) -> #(
      Model(todos: list.todos, draft: "", busy: False, error: None),
      effect.none(),
    )

    TodoListReturned(Error(error)) -> #(
      Model(
        ..model,
        busy: False,
        error: Some("Error: " <> string.inspect(error)),
      ),
      effect.none(),
    )
  }
}

// EFFECTS ---------------------------------------------------------------------

fn call_add(title: String) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.add_todo_func(), AddTodoRequest(title: title))
      |> promise.map(fn(result) { dispatch(TodoListReturned(result)) })

    Nil
  })
}

fn call_toggle(id: Int) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.toggle_todo_func(), ToggleTodoRequest(id: id))
      |> promise.map(fn(result) { dispatch(TodoListReturned(result)) })

    Nil
  })
}

fn call_delete(id: Int) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.delete_todo_func(), DeleteTodoRequest(id: id))
      |> promise.map(fn(result) { dispatch(TodoListReturned(result)) })

    Nil
  })
}
