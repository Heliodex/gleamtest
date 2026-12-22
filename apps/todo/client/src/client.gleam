import gleam/dict
import gleam/dynamic/decode
import gleam/int
import gleam/io
import gleam/javascript/promise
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
  type Message, type Model, AnimationFrame, BoardPushed, BoardReturned,
  DragMeasured, Model, NudgeMeasured, PointerMoved, PointerReleased,
  UserChangedSortOrder, UserChangedStatusFilter, UserNudgedHandle,
  UserPressedHandle, UserSelectedProject, UserSubmittedAddForm,
  UserSubmittedAddProjectForm, UserSubmittedDeleteForm,
  UserSubmittedDeleteProjectForm, UserSubmittedEditForm, UserSubmittedMoveForm,
  UserSubmittedToggleForm, UserTypedSearch, UserTypedTitle,
}
import plinth/browser/document
import plinth/browser/element
import plinth/browser/eventsource
import plinth/browser/message_event
import remote
import rpc_client
import shared.{
  type AddProjectRequest, type AddTodoRequest, type Board,
  type DeleteProjectRequest, type EditTodoRequest, type Todo, DeleteTodoRequest,
  MoveTodoRequest, ToggleTodoRequest,
}
import spring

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
  // No window-level listeners to install beyond the event stream: while a drag is active the root element carries pointer handlers (see `page.view`), and the handle press that starts a drag is a Lustre handler too.
  #(model, listen())
}

fn update(model: Model, message: Message) -> #(Model, Effect(Message)) {
  let #(model, first) = handle(model, message)
  let #(model, second) = catch_up(model)
  #(model, effect.batch([first, second]))
}

fn handle(model: Model, message: Message) -> #(Model, Effect(Message)) {
  case message {
    UserTypedTitle(text) -> #(Model(..model, draft: text), effect.none())

    BoardPushed(board) -> #(remember(model, board), effect.none())

    UserSubmittedAddForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> {
          let submitted = page.add_todo_request_from_fields(fields)
          // A blank title field falls back to the draft typed into the page's title input, so the shared rule sees the title that would be saved.
          let request = case string.trim(submitted.title) {
            "" -> shared.AddTodoRequest(..submitted, title: model.draft)
            _ -> submitted
          }
          case shared.validate_add_todo(request) {
            Error(message) -> #(
              Model(..model, error: Some(message)),
              effect.none(),
            )
            Ok(valid) -> #(
              Model(..model, busy: True, error: None),
              call_add(
                shared.AddTodoRequest(..valid, notes: string.trim(valid.notes)),
              ),
            )
          }
        }
      }

    UserSubmittedEditForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> {
          case
            shared.validate_edit_todo(page.edit_todo_request_from_fields(fields))
          {
            Error(message) -> #(
              Model(..model, error: Some(message)),
              effect.none(),
            )
            Ok(valid) -> #(
              Model(..model, busy: True, error: None),
              call_edit(
                shared.EditTodoRequest(..valid, notes: string.trim(valid.notes)),
              ),
            )
          }
        }
      }

    UserSubmittedAddProjectForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False ->
          case
            shared.validate_add_project(page.add_project_request_from_fields(
              fields,
            ))
          {
            Error(message) -> #(
              Model(..model, error: Some(message)),
              effect.none(),
            )
            Ok(valid) -> #(
              Model(..model, busy: True, error: None),
              call_add_project(valid),
            )
          }
      }

    UserSubmittedDeleteProjectForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> #(
          Model(..model, busy: True, error: None),
          call_delete_project(page.delete_project_request_from_fields(fields)),
        )
      }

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
      case model.busy {
        True -> #(model, effect.none())
        False -> #(
          Model(..model, busy: True, error: None),
          call_toggle(page.field_int(fields, page.id_field, -1)),
        )
      }

    UserSubmittedDeleteForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> #(
          Model(..model, busy: True, error: None),
          call_delete(page.field_int(fields, page.id_field, -1)),
        )
      }

    UserSubmittedMoveForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> {
          let request = page.move_todo_request_from_fields(fields)
          #(
            Model(..model, busy: True, error: None),
            call_move(request.id, request.index),
          )
        }
      }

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

    BoardReturned(Error(error)) ->
      fail(model, "Error: " <> string.inspect(error))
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
      effect.batch([frame, call_move(drag.id, drag.to_index)]),
    )
  }
}

fn call_move(id: Int, index: Int) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.move_todo_func(), MoveTodoRequest(id:, index:))
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
  })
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

fn call_add(request: AddTodoRequest) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.add_todo_func(), request)
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
  })
}

fn call_edit(request: EditTodoRequest) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.edit_todo_func(), request)
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
  })
}

fn call_toggle(id: Int) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.toggle_todo_func(), ToggleTodoRequest(id: id))
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
  })
}

fn call_delete(id: Int) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.delete_todo_func(), DeleteTodoRequest(id: id))
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
  })
}

fn call_add_project(request: AddProjectRequest) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.add_project_func(), request)
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
  })
}

fn call_delete_project(request: DeleteProjectRequest) -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.delete_project_func(), request)
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
  })
}
