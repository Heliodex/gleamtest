import formal/form.{type Schema}
import forms
import gleam/dict
import gleam/dynamic/decode
import gleam/int
import gleam/io
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import listkit.{type Drag, type Motion, Drag, Motion}
import listkit_client
import lustre
import lustre/effect.{type Effect}
import page.{
  type FormId, type Message, type Model, AddProjectForm, AddTaskForm,
  AnimationFrame, BoardPushed, BoardReturned, ClockTicked, DragMeasured, Model,
  NudgeMeasured, PointerMoved, PointerReleased, UserChangedSortOrder,
  UserChangedStatusFilter, UserEditedField, UserNudgedHandle, UserPressedHandle,
  UserSelectedProject, UserSubmittedAddForm, UserSubmittedAddProjectForm,
  UserSubmittedDeleteForm, UserSubmittedDeleteProjectForm, UserSubmittedEditForm,
  UserSubmittedMoveForm, UserSubmittedToggleForm, UserTypedSearch,
  UserTypedTitle,
}
import plinth/browser/document
import plinth/browser/element
import plinth/browser/eventsource
import plinth/browser/message_event
import remote.{type RemoteFunc, type RpcError}
import rpc_client
import shared.{type Board, type Todo, MoveTodoRequest}
import spring
import timers

pub fn main() {
  let app = lustre.application(init, update, page.view)
  let assert Ok(_) = lustre.start(app, "#app", initial_model_from_page())

  Nil
}

/// Hydration flags: the server renders the initial model into a `<script id="model">` JSON blob (see `shared/src/page.gleam`), and we decode it back into the exact model the server rendered with. Fall back to `page.initial_model()` if it's missing or malformed.
fn initial_model_from_page() -> Model {
  case document.query_selector("#model") {
    Error(_) -> {
      io.println("No model script found, starting empty")
      page.initial_model()
    }
    Ok(script) ->
      case json.parse(element.inner_text(script), page.model_decoder()) {
        Ok(model) -> model
        Error(error) -> {
          io.println(
            "Failed to decode server model, starting empty: "
            <> string.inspect(error),
          )
          page.initial_model()
        }
      }
  }
}

// UPDATE ----------------------------------------------------------------------

fn init(model: Model) -> #(Model, Effect(Message)) {
  // No window-level listeners to install beyond the event stream and the clock: while a drag is active the root element carries pointer handlers (see `page.view`), and the handle press that starts a drag is a Lustre handler too.
  #(model, effect.batch([listen(), timers.every(60_000, ClockTicked)]))
}

/// Apply 1 message. Public so tests can drive drags, pushes, and replies without a browser.
pub fn update(model: Model, message: Message) -> #(Model, Effect(Message)) {
  let #(model, first) = handle(model, message)
  let #(model, second) = catch_up(model)
  #(model, effect.batch([first, second]))
}

fn handle(model: Model, message: Message) -> #(Model, Effect(Message)) {
  case message {
    UserTypedTitle(text) -> #(
      page.clear_field_error(
        Model(..model, draft: text),
        AddTaskForm,
        forms.title_field,
      ),
      effect.none(),
    )

    UserEditedField(form, name) -> #(
      page.clear_field_error(model, form, name),
      effect.none(),
    )

    ClockTicked -> #(Model(..model, today: shared.today()), effect.none())

    BoardPushed(board) -> #(remember(model, board), effect.none())

    UserSubmittedAddForm(fields) -> {
      // A blank title field falls back to the draft typed into the page's title input, so the schema sees the title that would be saved.
      let title =
        list.key_find(fields, forms.title_field)
        |> result.unwrap("")
        |> string.trim
      let fields = case title {
        "" -> list.key_set(fields, forms.title_field, model.draft)
        _ -> fields
      }
      submit(
        model,
        Some(AddTaskForm),
        forms.add_todo(),
        fields,
        call(shared.add_todo_func()),
      )
    }

    UserSubmittedEditForm(fields) ->
      submit(
        model,
        page.edit_form_id(fields),
        forms.edit_todo(),
        fields,
        call(shared.edit_todo_func()),
      )

    UserSubmittedAddProjectForm(fields) ->
      submit(
        model,
        Some(AddProjectForm),
        forms.add_project(),
        fields,
        call(shared.add_project_func()),
      )

    UserSubmittedDeleteProjectForm(fields) ->
      submit(
        model,
        None,
        forms.delete_project(),
        fields,
        call(shared.delete_project_func()),
      )

    UserSelectedProject(selected) -> #(
      Model(..model, selected_project: selected),
      effect.none(),
    )

    UserTypedSearch(text) -> #(Model(..model, search: text), effect.none())

    UserChangedStatusFilter(value) -> #(
      Model(..model, status_filter: page.status_filter_from_string(value)),
      effect.none(),
    )

    UserChangedSortOrder(value) -> #(
      Model(..model, sort_order: page.sort_order_from_string(value)),
      effect.none(),
    )

    UserSubmittedToggleForm(fields) ->
      submit(
        model,
        None,
        forms.toggle_todo(),
        fields,
        call(shared.toggle_todo_func()),
      )

    UserSubmittedDeleteForm(fields) ->
      submit(
        model,
        None,
        forms.delete_todo(),
        fields,
        call(shared.delete_todo_func()),
      )

    UserSubmittedMoveForm(fields) ->
      submit(
        model,
        None,
        forms.move_todo(),
        fields,
        call(shared.move_todo_func()),
      )

    BoardReturned(Ok(board)) -> {
      let model =
        Model(..remember(model, board), draft: "", busy: False, error: None)
      // A newer board may already have been pushed, in which case this reply is out of date.
      case board.revision >= model.revision {
        True -> show(model, board)
        False -> #(model, effect.none())
      }
    }

    AnimationFrame(now) -> {
      let #(motion, frame) = tick(model.motion, now)
      #(Model(..model, motion:), frame)
    }

    UserPressedHandle(id, y) ->
      case model.busy, model.motion.drag, page.drag_enabled(model) {
        False, None, True -> #(
          model,
          listkit_client.measure(model.motion.shifts, fn(slots) {
            DragMeasured(id, y, slots)
          }),
        )
        _, _, _ -> #(model, effect.none())
      }

    DragMeasured(id, y, slots) ->
      case listkit.index_of(slots, id) {
        Error(_) -> #(model, effect.none())
        Ok(from) -> {
          let drag = Drag(id, y, y, slots, from, from)
          let motion =
            Motion(
              ..model.motion,
              drag: Some(drag),
              shifts: dict.delete(model.motion.shifts, id),
            )
          #(Model(..model, motion:), effect.none())
        }
      }

    PointerMoved(y) ->
      case model.motion.drag {
        None -> #(model, effect.none())
        Some(drag) -> {
          let drag =
            Drag(..drag, current_y: y, to_index: listkit.drop_index(drag, y))
          let motion =
            Motion(
              ..model.motion,
              drag: Some(drag),
              shifts: listkit.retarget_shifts(model.motion.shifts, drag),
            )
          let #(motion, frame) =
            listkit_client.ensure_frame_loop(motion, AnimationFrame)
          #(Model(..model, motion:), frame)
        }
      }

    PointerReleased ->
      case model.motion.drag {
        None -> #(model, effect.none())
        Some(drag) -> {
          let #(model, effects) = drop(model, drag)
          #(model, effects)
        }
      }

    UserNudgedHandle(id, delta) ->
      case model.busy, model.motion.drag, page.drag_enabled(model) {
        False, None, True -> #(
          model,
          listkit_client.measure(model.motion.shifts, fn(slots) {
            NudgeMeasured(id, delta, slots)
          }),
        )
        _, _, _ -> #(model, effect.none())
      }

    // A keyboard move is a drag that never moves the pointer: drop straight at the neighbouring index and let the springs carry both todos there.
    NudgeMeasured(id, delta, slots) ->
      case listkit.index_of(slots, id) {
        Error(_) -> #(model, effect.none())
        Ok(from) -> {
          let to = int.clamp(from + delta, min: 0, max: list.length(slots) - 1)
          let #(model, effects) =
            drop(model, Drag(id, 0.0, 0.0, slots, from, to))
          #(model, effect.batch([effects, listkit_client.refocus_handle(id)]))
        }
      }

    // A refusal carries the shared message, so it reads the same as the client-side check that would have caught it.
    BoardReturned(Error(remote.Refused(message))) -> fail(model, message)

    BoardReturned(Error(error)) -> fail(model, describe(error))
  }
}

// FORMS -----------------------------------------------------------------------

/// Read a submitted form with its schema and send the request, unless one is already in flight. A refused form shows its messages, under the inputs of `form` where there is one.
fn submit(
  model: Model,
  form: Option(FormId),
  schema: Schema(request),
  fields: List(#(String, String)),
  send: fn(request) -> Effect(Message),
) -> #(Model, Effect(Message)) {
  case model.busy, forms.read(schema, fields) {
    True, _ -> #(model, effect.none())
    False, Error(errors) -> #(
      page.refuse(model, form, [], errors),
      effect.none(),
    )
    False, Ok(request) -> #(
      Model(..model, busy: True, error: None, field_errors: None),
      send(request),
    )
  }
}

// ERRORS ----------------------------------------------------------------------

/// The message shown for a failed call. It is written out here, because `string.inspect` gives renamed constructors in a minified build.
fn describe(error: RpcError) -> String {
  case error {
    remote.NetworkError(cause) -> "Could not reach the server: " <> cause
    remote.Refused(message) -> message
    remote.BadStatus(status, _) ->
      "The server answered with status " <> int.to_string(status) <> "."
    remote.DecodeError(_) -> "The server's reply could not be read."
  }
}

// SERVER BOARDS ---------------------------------------------------------------

/// Keep `board` if it is the newest one seen from the server.
fn remember(model: Model, board: Board) -> Model {
  case model.latest {
    Some(latest) if latest.revision > board.revision -> model
    _ -> Model(..model, latest: Some(board))
  }
}

/// Put a server board on screen, animating whatever it adds, removes, or moves.
fn show(model: Model, board: Board) -> #(Model, Effect(Message)) {
  let motion =
    listkit.reconcile(model.motion, model.todos, board.todos, fn(task) {
      task.id
    })
  let #(motion, frame) =
    listkit_client.ensure_frame_loop(motion, AnimationFrame)
  #(
    Model(
      ..model,
      todos: board.todos,
      projects: board.projects,
      revision: board.revision,
      selected_project: validated_selected_project(
        model.selected_project,
        board.projects,
      ),
      motion:,
    ),
    frame,
  )
}

/// A failed change is reported, and the last server board is shown again, which undoes a reorder that was shown early.
fn fail(model: Model, message: String) -> #(Model, Effect(Message)) {
  let model = Model(..model, busy: False, error: Some(message))
  case model.latest {
    Some(board) -> show(model, board)
    None -> #(model, effect.none())
  }
}

/// Show a board that arrived while a request or a drag was in progress.
fn catch_up(model: Model) -> #(Model, Effect(Message)) {
  case model.busy, model.motion.drag, model.latest {
    False, None, Some(board) if board.revision > model.revision ->
      show(model, board)
    _, _, _ -> #(model, effect.none())
  }
}

// REORDERING ------------------------------------------------------------------

/// Commit a reorder. The list is reordered immediately (the same `shared.move_todo` the server runs), so every todo's resting position jumps; each one's spring is rebased by that jump so nothing visibly moves, then eases to rest. The dragged card starts from wherever the pointer left it.
fn drop(model: Model, drag: Drag) -> #(Model, Effect(Message)) {
  let rest = listkit.others(drag)
  let first_top =
    list.first(drag.slots) |> result.map(fn(s) { s.top }) |> result.unwrap(0.0)
  let new_top =
    first_top
    +. {
      list.take(rest, drag.to_index)
      |> list.fold(0.0, fn(acc, s) { acc +. s.height })
    }
  let old_top =
    list.find(drag.slots, fn(s) { s.id == drag.id })
    |> result.map(fn(s) { s.top })
    |> result.unwrap(new_top)

  // Pointer drags already moved the neighbours; a nudge (start == current) didn't, so its neighbours start from their old place, one slot away.
  let shifts =
    list.fold(rest, model.motion.shifts, fn(shifts, slot) {
      let target = listkit.shift_target(drag, slot.id)
      let current = case dict.get(shifts, slot.id) {
        Ok(s) -> s
        Error(_) -> spring.new(0.0, 0.0)
      }
      let rebased =
        spring.Spring(
          ..current,
          position: current.position -. target,
          target: 0.0,
        )
      case spring.at_rest(rebased) {
        True -> dict.delete(shifts, slot.id)
        False -> dict.insert(shifts, slot.id, rebased)
      }
    })
  let residual = drag.current_y -. drag.start_y -. { new_top -. old_top }
  let shifts = dict.insert(shifts, drag.id, spring.new(residual, 0.0))

  let motion = Motion(..model.motion, drag: None, shifts:)
  let #(motion, frame) =
    listkit_client.ensure_frame_loop(motion, AnimationFrame)

  case drag.to_index == drag.from_index {
    True -> #(Model(..model, motion:), frame)
    False -> #(
      Model(
        ..model,
        todos: shared.move_todo_in_project(model.todos, drag.id, drag.to_index),
        busy: True,
        error: None,
        motion:,
      ),
      effect.batch([
        frame,
        call(shared.move_todo_func())(MoveTodoRequest(drag.id, drag.to_index)),
      ]),
    )
  }
}

// REMOTE CALLS ----------------------------------------------------------------

/// The effect that sends a request to `func`, whose reply is the new board.
fn call(func: RemoteFunc(request, Board)) -> fn(request) -> Effect(Message) {
  rpc_client.invoke(func, _, BoardReturned)
}

// MOTION ----------------------------------------------------------------------

/// Advance the animation by 1 frame. Public so tests can step the animation with synthetic timestamps instead of a real frame source.
pub fn tick(
  motion: Motion(Todo),
  now: Float,
) -> #(Motion(Todo), Effect(Message)) {
  listkit_client.tick(motion, now, AnimationFrame, fn(task) { task.id })
}

// EFFECTS ---------------------------------------------------------------------

fn validated_selected_project(
  selected: Option(Int),
  projects: List(shared.Project),
) -> Option(Int) {
  case selected {
    Some(id) ->
      case list.any(projects, fn(project) { project.id == id }) {
        True -> Some(id)
        False -> None
      }
    None -> None
  }
}

/// Subscribe to the boards that the server pushes. The browser reconnects by itself if the stream drops.
fn listen() -> Effect(Message) {
  effect.from(fn(dispatch) {
    case eventsource.constructor() {
      Error(Nil) -> io.println("Live updates are not available")
      Ok(open) ->
        eventsource.on_message(open(page.events_path, False), fn(event) {
          case decode.run(message_event.data(event), decode.string) {
            Error(_) -> io.println("A pushed event carried no text")
            Ok(text) ->
              case json.parse(text, shared.board_codec().decoder) {
                Ok(board) -> dispatch(BoardPushed(board))
                Error(error) ->
                  io.println(
                    "Failed to decode pushed board: " <> string.inspect(error),
                  )
              }
          }
        })
    }
  })
}
