import gleam/dict
import gleam/float
import gleam/javascript/promise
import gleam/json
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/set
import gleam/string
import lustre
import lustre/effect.{type Effect}
import page.{
  type Message, type Model, type Motion, AnimationFrame, Model, Motion,
  TodoListReturned, UserSubmittedAddForm, UserSubmittedDeleteForm,
  UserSubmittedToggleForm, UserTypedTitle,
}
import plinth/browser/document
import plinth/browser/element
import plinth/browser/window
import rpc_client
import shared.{type Todo, AddTodoRequest, DeleteTodoRequest, ToggleTodoRequest}
import spring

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

    TodoListReturned(Ok(list)) -> {
      let motion = reconcile(model.motion, model.todos, list.todos)
      let #(motion, frame) = ensure_frame_loop(motion)
      #(
        Model(todos: list.todos, draft: "", busy: False, error: None, motion:),
        frame,
      )
    }

    AnimationFrame(now) -> {
      let #(motion, frame) = tick(model.motion, now)
      #(Model(..model, motion:), frame)
    }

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

// MOTION ----------------------------------------------------------------------

/// Diff the old and new todo lists into spring targets: new ids spring in from 0, removed ids keep rendering at their old index and spring out to 0. A todo removed while still entering carries its current position and velocity into the exit.
fn reconcile(motion: Motion, old: List(Todo), new: List(Todo)) -> Motion {
  let old_ids = set.from_list(list.map(old, fn(task) { task.id }))
  let new_ids = set.from_list(list.map(new, fn(task) { task.id }))

  let springs =
    list.fold(new, motion.springs, fn(springs, task) {
      case set.contains(old_ids, task.id) {
        True -> springs
        False -> dict.insert(springs, task.id, spring.new(0.0, 1.0))
      }
    })

  let removed =
    old
    |> list.index_map(fn(task, index) { #(index, task) })
    |> list.filter(fn(entry) { !set.contains(new_ids, { entry.1 }.id) })

  let springs =
    list.fold(removed, springs, fn(springs, entry) {
      let current =
        dict.get(springs, { entry.1 }.id) |> result.unwrap(spring.new(1.0, 1.0))
      dict.insert(springs, { entry.1 }.id, spring.retarget(current, 0.0))
    })

  Motion(..motion, springs:, leaving: list.append(motion.leaving, removed))
}

/// Start the requestAnimationFrame loop if there is something to animate and it isn't already running.
fn ensure_frame_loop(motion: Motion) -> #(Motion, Effect(Message)) {
  case dict.is_empty(motion.springs), motion.last_frame {
    True, _ -> #(motion, effect.none())
    False, Some(_) -> #(motion, effect.none())
    // -1.0 marks "running, no timestamp yet"; the first tick uses a nominal frame.
    False, None -> #(Motion(..motion, last_frame: Some(-1.0)), next_frame())
  }
}

/// Advance every spring by the real time since the last frame, drop settled ones (and the leaving todos they belonged to), and keep the loop going only while anything is still moving.
fn tick(motion: Motion, now: Float) -> #(Motion, Effect(Message)) {
  let dt = case motion.last_frame {
    Some(last) if last >=. 0.0 -> float.min({ now -. last } /. 1000.0, 0.064)
    _ -> 1.0 /. 60.0
  }

  let stepped = dict.map_values(motion.springs, fn(_, s) { spring.step(s, dt) })
  let springs = dict.filter(stepped, fn(_, s) { !spring.at_rest(s) })
  let leaving =
    list.filter(motion.leaving, fn(entry) {
      dict.has_key(springs, { entry.1 }.id)
    })

  case dict.is_empty(springs) {
    True -> #(Motion(springs:, leaving:, last_frame: None), effect.none())
    False -> #(Motion(springs:, leaving:, last_frame: Some(now)), next_frame())
  }
}

fn next_frame() -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      window.request_animation_frame(fn(now) { dispatch(AnimationFrame(now)) })
    Nil
  })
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
