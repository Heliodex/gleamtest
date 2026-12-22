import gleam/dict
import gleam/option.{None}
import gleeunit
import gleeunit/should
import listkit.{Drag, Slot}

pub fn main() -> Nil {
  gleeunit.main()
}

fn slots() -> List(listkit.Slot) {
  [Slot(1, 0.0, 10.0), Slot(2, 10.0, 10.0), Slot(3, 20.0, 10.0)]
}

fn drag(from: Int, to: Int, id: Int) -> listkit.Drag {
  Drag(
    id:,
    start_y: 0.0,
    current_y: 0.0,
    slots: slots(),
    from_index: from,
    to_index: to,
  )
}

pub fn drop_index_follows_the_dragged_centre_test() {
  let dragged = drag(0, 0, 1)
  listkit.drop_index(dragged, 0.0) |> should.equal(0)
  listkit.drop_index(dragged, 11.0) |> should.equal(1)
  listkit.drop_index(dragged, 100.0) |> should.equal(2)
  listkit.drop_index(drag(2, 2, 3), -100.0) |> should.equal(0)
}

pub fn neighbours_that_were_passed_make_room_test() {
  let down = drag(0, 2, 1)
  listkit.shift_target(down, 2) |> should.equal(-10.0)
  listkit.shift_target(down, 3) |> should.equal(-10.0)
  let up = drag(2, 1, 3)
  listkit.shift_target(up, 1) |> should.equal(0.0)
  listkit.shift_target(up, 2) |> should.equal(10.0)
}

pub fn added_items_enter_and_removed_items_leave_in_place_test() {
  let motion =
    listkit.reconcile(listkit.no_motion(), [1, 2], [2, 3], fn(id) { id })
  motion.leaving |> should.equal([#(0, 1)])
  let assert Ok(entering) = dict.get(motion.springs, 3)
  entering.target |> should.equal(1.0)
  let assert Ok(leaving) = dict.get(motion.springs, 1)
  leaving.target |> should.equal(0.0)
  dict.has_key(motion.springs, 2) |> should.be_false
}

pub fn settled_motion_stops_and_forgets_what_left_test() {
  let motion = listkit.reconcile(listkit.no_motion(), [1], [], fn(id) { id })
  let settled = settle(motion, 0.0, 200)
  settled.leaving |> should.equal([])
  listkit.is_moving(settled) |> should.be_false
  settled.last_frame |> should.equal(None)
}

fn settle(
  motion: listkit.Motion(Int),
  now: Float,
  frames: Int,
) -> listkit.Motion(Int) {
  case frames {
    0 -> motion
    _ ->
      settle(listkit.step(motion, now, fn(id) { id }), now +. 16.0, frames - 1)
  }
}
