//// The animated-list core shared by Gleam client apps: motion state, drag maths, and pure spring stepping. Types only where possible, so it compiles on both targets.

import gleam/dict.{type Dict}
import gleam/float
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/set
import spring.{type Spring}

/// Client-only animation state for a list of items. It is never serialised: the server always renders every item fully settled, and a freshly hydrated client starts with nothing in flight.
pub type Motion(item) {
  Motion(
    /// One spring per item that is entering (0 → 1) or leaving (→ 0). Items without a spring are at rest, fully shown.
    springs: Dict(Int, Spring),
    /// Items the server has already deleted but which are still animating out, with the index they were removed from so they shrink in place.
    leaving: List(#(Int, item)),
    /// Vertical offsets in px, one spring per item being nudged out of the way of a drag or easing into its new place after a drop. At rest at 0 they are dropped.
    shifts: Dict(Int, Spring),
    /// The reorder in progress, if any.
    drag: Option(Drag),
    /// Timestamp of the previous animation frame, or `None` when no frame loop is running.
    last_frame: Option(Float),
  )
}

/// An item's slot as measured on screen when a drag starts. Heights include the gap below each card, so shifting a neighbour by the dragged slot's height lands it exactly in the vacated spot.
pub type Slot {
  Slot(id: Int, top: Float, height: Float)
}

pub type Drag {
  Drag(
    id: Int,
    start_y: Float,
    current_y: Float,
    slots: List(Slot),
    from_index: Int,
    to_index: Int,
  )
}

pub fn no_motion() -> Motion(item) {
  Motion(
    springs: dict.new(),
    leaving: [],
    shifts: dict.new(),
    drag: None,
    last_frame: None,
  )
}

pub fn index_of(slots: List(Slot), id: Int) -> Result(Int, Nil) {
  slots
  |> list.index_map(fn(slot, index) { #(slot.id, index) })
  |> list.key_find(id)
}

pub fn others(drag: Drag) -> List(Slot) {
  list.filter(drag.slots, fn(slot) { slot.id != drag.id })
}

fn center(slot: Slot) -> Float {
  slot.top +. slot.height /. 2.0
}

/// Where the dragged todo would land: the number of other todos whose centre is above the dragged card's centre. That's directly the index `shared.move_todo` wants.
pub fn drop_index(drag: Drag, y: Float) -> Int {
  case list.find(drag.slots, fn(slot) { slot.id == drag.id }) {
    Error(_) -> drag.from_index
    Ok(dragged) -> {
      let dragged_center = center(dragged) +. y -. drag.start_y
      list.count(others(drag), fn(slot) { center(slot) <. dragged_center })
    }
  }
}

/// How far each other todo must move to open a gap at `to_index`: the ones the dragged card has passed step one dragged-slot height towards where it came from.
pub fn shift_target(drag: Drag, slot_id: Int) -> Float {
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

pub fn retarget_shifts(
  shifts: Dict(Int, Spring),
  drag: Drag,
) -> Dict(Int, Spring) {
  list.fold(others(drag), shifts, fn(shifts, slot) {
    let target = shift_target(drag, slot.id)
    case dict.get(shifts, slot.id), target == 0.0 {
      Ok(s), _ -> dict.insert(shifts, slot.id, spring.retarget(s, target))
      Error(_), True -> shifts
      Error(_), False -> dict.insert(shifts, slot.id, spring.new(0.0, target))
    }
  })
}

/// Diff the old and new todo lists into spring targets: new ids spring in from 0, removed ids keep rendering at their old index and spring out to 0. A todo removed while still entering carries its current position and velocity into the exit.
pub fn reconcile(
  motion: Motion(item),
  old: List(item),
  new: List(item),
  id_of: fn(item) -> Int,
) -> Motion(item) {
  let old_ids = set.from_list(list.map(old, fn(task) { id_of(task) }))
  let new_ids = set.from_list(list.map(new, fn(task) { id_of(task) }))

  let springs =
    list.fold(new, motion.springs, fn(springs, task) {
      case set.contains(old_ids, id_of(task)) {
        True -> springs
        False -> dict.insert(springs, id_of(task), spring.new(0.0, 1.0))
      }
    })

  let removed =
    old
    |> list.index_map(fn(task, index) { #(index, task) })
    |> list.filter(fn(entry) { !set.contains(new_ids, id_of({ entry.1 })) })

  let springs =
    list.fold(removed, springs, fn(springs, entry) {
      let current =
        dict.get(springs, id_of({ entry.1 }))
        |> result.unwrap(spring.new(1.0, 1.0))
      dict.insert(springs, id_of({ entry.1 }), spring.retarget(current, 0.0))
    })

  Motion(..motion, springs:, leaving: list.append(motion.leaving, removed))
}

pub fn is_moving(motion: Motion(item)) -> Bool {
  let moving = fn(_, s) { !spring.at_rest(s) }
  !dict.is_empty(dict.filter(motion.springs, moving))
  || !dict.is_empty(dict.filter(motion.shifts, moving))
}

/// Advance every spring by the real time since the last frame and drop settled ones (and the leaving items they belonged to), updating `last_frame` for the frame loop the caller drives. Pure, so tests can step the animation with synthetic timestamps instead of a real frame source.
pub fn step(
  motion: Motion(item),
  now: Float,
  id_of: fn(item) -> Int,
) -> Motion(item) {
  let dt = case motion.last_frame {
    Some(last) if last >=. 0.0 -> float.min({ now -. last } /. 1000.0, 0.064)
    _ -> 1.0 /. 60.0
  }

  let stepped = dict.map_values(motion.springs, fn(_, s) { spring.step(s, dt) })
  let springs = dict.filter(stepped, fn(_, s) { !spring.at_rest(s) })
  let leaving =
    list.filter(motion.leaving, fn(entry) {
      dict.has_key(springs, id_of({ entry.1 }))
    })

  // A shift resting at a non-zero target (a neighbour holding a gap open mid-drag) must stay, or it would snap back.
  let shifts =
    motion.shifts
    |> dict.map_values(fn(_, s) { spring.step(s, dt) })
    |> dict.filter(fn(_, s) { !{ spring.at_rest(s) && s.target == 0.0 } })

  let motion = Motion(..motion, springs:, leaving:, shifts:)
  case is_moving(motion) {
    False -> Motion(..motion, last_frame: None)
    True -> Motion(..motion, last_frame: Some(now))
  }
}
