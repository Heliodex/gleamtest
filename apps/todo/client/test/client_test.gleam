import client
import gleam/dict
import gleam/list
import gleam/option.{None, Some}
import gleeunit
import gleeunit/should
import listkit.{type Motion, Motion}
import shared.{type Todo}
import spring

pub fn main() -> Nil {
  gleeunit.main()
}

// gleeunit test functions end in `_test`
pub fn hello_world_test() {
  let name = "Joe"
  let greeting = "Hello, " <> name <> "!"

  assert greeting == "Hello, Joe!"
}

fn motion_with_spring() -> Motion(Todo) {
  Motion(
    springs: dict.from_list([#(1, spring.new(0.0, 1.0))]),
    leaving: [],
    shifts: dict.new(),
    drag: None,
    last_frame: Some(0.0),
  )
}

pub fn tick_steps_springs_with_synthetic_timestamps_test() {
  // The frame loop is stepped deterministically with made-up timestamps, with no browser frame source involved.
  let #(settled, _) =
    list.repeat(Nil, 120)
    |> list.fold(#(motion_with_spring(), 0.0), fn(acc, _) {
      let #(motion, now) = acc
      let #(next, _) = client.tick(motion, now +. 16.0)
      #(next, now +. 16.0)
    })

  settled.springs |> dict.is_empty() |> should.be_true()
  settled.last_frame |> should.equal(None)
}

pub fn tick_clamps_long_gaps_test() {
  // A long gap, as produced by a background tab waking up, is stepped by at most 64ms, so the spring is still moving afterwards.
  let #(motion, _) = client.tick(motion_with_spring(), 100_000.0)

  motion.springs |> dict.is_empty() |> should.be_false()
  motion.last_frame |> should.equal(Some(100_000.0))
}
