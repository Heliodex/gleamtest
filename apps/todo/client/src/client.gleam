import gleam/dict.{type Dict}
import gleam/float
import gleam/int
import gleam/io
import gleam/javascript/array
import gleam/javascript/promise
import gleam/json
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set
import gleam/string
import lustre
import lustre/effect.{type Effect}
import page.{
  type Drag, type Message, type Model, type Motion, type Slot, AnimationFrame,
  BoardReturned, Drag, DragMeasured, Model, Motion, NudgeMeasured, PointerMoved,
  PointerReleased, Slot, UserChangedSortOrder, UserChangedStatusFilter,
  UserNudgedHandle, UserPolled, UserPressedHandle, UserSelectedProject,
  UserSubmittedAddForm, UserSubmittedAddProjectForm, UserSubmittedDeleteForm,
  UserSubmittedDeleteProjectForm, UserSubmittedEditForm, UserSubmittedToggleForm,
  UserTypedSearch, UserTypedTitle,
}
import plinth/browser/document
import plinth/browser/dom_rect
import plinth/browser/element
import plinth/browser/window
import rpc_client
import shared.{
  type AddProjectRequest, type AddTodoRequest, type DeleteProjectRequest,
  type EditTodoRequest, type Todo, AddProjectRequest, DeleteTodoRequest,
  MoveTodoRequest, ToggleTodoRequest,
}
import spring.{type Spring}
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
  // No window-level listeners to install beyond polling: while a drag is active the root element carries pointer handlers (see `page.view`), and the handle press that starts a drag is a Lustre handler too.
  #(model, timers.every(5000, UserPolled))
}

fn update(model: Model, message: Message) -> #(Model, Effect(Message)) {
  case message {
    UserTypedTitle(text) -> #(Model(..model, draft: text), effect.none())

    UserPolled ->
      case model.busy, model.motion.drag {
        False, None -> #(model, call_list())
        _, _ -> #(model, effect.none())
      }

    UserSubmittedAddForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> {
          let request = page.add_todo_request_from_fields(fields)
          let title = case string.trim(request.title) {
            "" -> string.trim(model.draft)
            trimmed -> trimmed
          }
          case title {
            "" -> #(
              Model(..model, error: Some("Title cannot be empty.")),
              effect.none(),
            )
            _ -> #(
              Model(..model, busy: True, error: None),
              call_add(
                shared.AddTodoRequest(
                  ..request,
                  title:,
                  notes: string.trim(request.notes),
                ),
              ),
            )
          }
        }
      }

    UserSubmittedEditForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False -> {
          let request = page.edit_todo_request_from_fields(fields)
          case string.trim(request.title) {
            "" -> #(
              Model(..model, error: Some("Title cannot be empty.")),
              effect.none(),
            )
            title -> #(
              Model(..model, busy: True, error: None),
              call_edit(
                shared.EditTodoRequest(
                  ..request,
                  title:,
                  notes: string.trim(request.notes),
                ),
              ),
            )
          }
        }
      }

    UserSubmittedAddProjectForm(fields) ->
      case model.busy {
        True -> #(model, effect.none())
        False ->
          case string.trim(page.add_project_request_from_fields(fields).name) {
            "" -> #(
              Model(..model, error: Some("Project name cannot be empty.")),
              effect.none(),
            )
            name -> #(
              Model(..model, busy: True, error: None),
              call_add_project(AddProjectRequest(name:)),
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

    BoardReturned(Ok(board)) -> {
      let motion = reconcile(model.motion, model.todos, board.todos)
      let #(motion, frame) = ensure_frame_loop(motion)
      #(
        Model(
          ..model,
          todos: board.todos,
          projects: board.projects,
          draft: "",
          busy: False,
          error: None,
          selected_project: validated_selected_project(
            model.selected_project,
            board.projects,
          ),
          motion:,
        ),
        frame,
      )
    }

    AnimationFrame(now) -> {
      let #(motion, frame) = tick(model.motion, now)
      #(Model(..model, motion:), frame)
    }

    UserPressedHandle(id, y) ->
      case model.busy, model.motion.drag, page.drag_enabled(model) {
        False, None, True -> #(
          model,
          measure(model.motion.shifts, fn(slots) { DragMeasured(id, y, slots) }),
        )
        _, _, _ -> #(model, effect.none())
      }

    DragMeasured(id, y, slots) ->
      case index_of(slots, id) {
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
          let drag = Drag(..drag, current_y: y, to_index: drop_index(drag, y))
          let motion =
            Motion(
              ..model.motion,
              drag: Some(drag),
              shifts: retarget_shifts(model.motion.shifts, drag),
            )
          let #(motion, frame) = ensure_frame_loop(motion)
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
          measure(model.motion.shifts, fn(slots) {
            NudgeMeasured(id, delta, slots)
          }),
        )
        _, _, _ -> #(model, effect.none())
      }

    // A keyboard move is a drag that never moves the pointer: drop straight at the neighbouring index and let the springs carry both todos there.
    NudgeMeasured(id, delta, slots) ->
      case index_of(slots, id) {
        Error(_) -> #(model, effect.none())
        Ok(from) -> {
          let to = int.clamp(from + delta, min: 0, max: list.length(slots) - 1)
          let #(model, effects) =
            drop(model, Drag(id, 0.0, 0.0, slots, from, to))
          #(model, effect.batch([effects, refocus_handle(id)]))
        }
      }

    BoardReturned(Error(error)) -> #(
      Model(
        ..model,
        busy: False,
        error: Some("Error: " <> string.inspect(error)),
      ),
      effect.none(),
    )
  }
}

// REORDERING ------------------------------------------------------------------

fn index_of(slots: List(Slot), id: Int) -> Result(Int, Nil) {
  slots
  |> list.index_map(fn(slot, index) { #(slot.id, index) })
  |> list.key_find(id)
}

fn others(drag: Drag) -> List(Slot) {
  list.filter(drag.slots, fn(slot) { slot.id != drag.id })
}

fn center(slot: Slot) -> Float {
  slot.top +. slot.height /. 2.0
}

/// Where the dragged todo would land: the number of other todos whose centre is above the dragged card's centre. That's directly the index `shared.move_todo` wants.
fn drop_index(drag: Drag, y: Float) -> Int {
  case list.find(drag.slots, fn(slot) { slot.id == drag.id }) {
    Error(_) -> drag.from_index
    Ok(dragged) -> {
      let dragged_center = center(dragged) +. y -. drag.start_y
      list.count(others(drag), fn(slot) { center(slot) <. dragged_center })
    }
  }
}

/// How far each other todo must move to open a gap at `to_index`: the ones the dragged card has passed step one dragged-slot height towards where it came from.
fn shift_target(drag: Drag, slot_id: Int) -> Float {
  let height =
    list.find(drag.slots, fn(slot) { slot.id == drag.id })
    |> result.map(fn(slot) { slot.height })
    |> result.unwrap(0.0)
  case index_of(drag.slots, slot_id) {
    Error(_) -> 0.0
    Ok(i) ->
      case drag.from_index < drag.to_index, drag.to_index < drag.from_index {
        True, _ if i > drag.from_index && i <= drag.to_index -> 0.0 -. height
        _, True if i >= drag.to_index && i < drag.from_index -> height
        _, _ -> 0.0
      }
  }
}

fn retarget_shifts(shifts: Dict(Int, Spring), drag: Drag) -> Dict(Int, Spring) {
  list.fold(others(drag), shifts, fn(shifts, slot) {
    let target = shift_target(drag, slot.id)
    case dict.get(shifts, slot.id), target == 0.0 {
      Ok(s), _ -> dict.insert(shifts, slot.id, spring.retarget(s, target))
      Error(_), True -> shifts
      Error(_), False -> dict.insert(shifts, slot.id, spring.new(0.0, target))
    }
  })
}

/// Commit a reorder. The list is reordered immediately (the same `shared.move_todo` the server runs), so every todo's resting position jumps; each one's spring is rebased by that jump so nothing visibly moves, then eases to rest. The dragged card starts from wherever the pointer left it.
fn drop(model: Model, drag: Drag) -> #(Model, Effect(Message)) {
  let rest = others(drag)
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
      let target = shift_target(drag, slot.id)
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
  let #(motion, frame) = ensure_frame_loop(motion)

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

/// Measure every live todo slot through plinth, top to bottom. Rects include the slot's current translateY shift, so subtract the shift the model applied (from `shifts`) to get the resting layout the drag maths assumes. Measurement only happens when no drag is active, so shifts are the only transform in play.
fn measure_slots(shifts: Dict(Int, Spring)) -> List(Slot) {
  document.query_selector_all(".todo-slot[data-id]")
  |> array.to_list
  |> list.filter_map(fn(el) {
    case
      element.get_attribute(el, "aria-hidden"),
      element.dataset_get(el, "id")
    {
      Ok("true"), _ -> Error(Nil)
      _, Ok(id_text) ->
        case int.parse(id_text) {
          Error(_) -> Error(Nil)
          Ok(id) -> {
            let rect = element.get_bounding_client_rect(el)
            let shift =
              dict.get(shifts, id)
              |> result.map(fn(s) { s.position })
              |> result.unwrap(0.0)
            Ok(Slot(
              id:,
              top: dom_rect.y(rect) -. shift,
              height: dom_rect.height(rect),
            ))
          }
        }
      _, _ -> Error(Nil)
    }
  })
}

fn measure(
  shifts: Dict(Int, Spring),
  to_message: fn(List(Slot)) -> Message,
) -> Effect(Message) {
  effect.from(fn(dispatch) { dispatch(to_message(measure_slots(shifts))) })
}

/// Moving a keyed node in the DOM can drop focus, so put it back on the handle once the new order has painted.
fn refocus_handle(id: Int) -> Effect(Message) {
  effect.after_paint(fn(_, _) {
    let selector =
      ".todo-slot[data-id=\"" <> int.to_string(id) <> "\"] .todo__handle"
    case document.query_selector(selector) {
      Ok(handle) -> {
        // Plinth focus takes no options, so the scroll position is restored if focusing moved it.
        let before_x = window.scroll_x(window.self())
        let before_y = window.scroll_y(window.self())
        element.focus(handle)
        case
          window.scroll_x(window.self()) == before_x
          && window.scroll_y(window.self()) == before_y
        {
          True -> Nil
          False ->
            element.scroll_to(
              document.body(),
              int.to_float(before_y),
              int.to_float(before_x),
              "instant",
            )
        }
      }
      Error(_) -> Nil
    }
  })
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
  case is_moving(motion), motion.last_frame {
    False, _ -> #(motion, effect.none())
    True, Some(_) -> #(motion, effect.none())
    // -1.0 marks "running, no timestamp yet"; the first tick uses a nominal frame.
    True, None -> #(Motion(..motion, last_frame: Some(-1.0)), next_frame())
  }
}

fn is_moving(motion: Motion) -> Bool {
  let moving = fn(_, s) { !spring.at_rest(s) }
  !dict.is_empty(dict.filter(motion.springs, moving))
  || !dict.is_empty(dict.filter(motion.shifts, moving))
}

/// Advance every spring by the real time since the last frame, drop settled ones (and the leaving todos they belonged to), and keep the loop going only while anything is still moving. Public so tests can step the animation with synthetic timestamps instead of a real frame source.
pub fn tick(motion: Motion, now: Float) -> #(Motion, Effect(Message)) {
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

  // A shift resting at a non-zero target (a neighbour holding a gap open mid-drag) must stay, or it would snap back.
  let shifts =
    motion.shifts
    |> dict.map_values(fn(_, s) { spring.step(s, dt) })
    |> dict.filter(fn(_, s) { !{ spring.at_rest(s) && s.target == 0.0 } })

  let motion = Motion(..motion, springs:, leaving:, shifts:)
  case is_moving(motion) {
    False -> #(Motion(..motion, last_frame: None), effect.none())
    True -> #(Motion(..motion, last_frame: Some(now)), next_frame())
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

fn call_list() -> Effect(Message) {
  effect.from(fn(dispatch) {
    let _ =
      rpc_client.invoke(shared.list_todos_func(), shared.ListTodosRequest)
      |> promise.map(fn(result) { dispatch(BoardReturned(result)) })

    Nil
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
