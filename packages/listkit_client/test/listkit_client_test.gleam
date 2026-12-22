import gleam/dict
import gleam/option.{None, Some}
import gleeunit
import gleeunit/should
import listkit.{Motion, Slot}
import listkit_client
import lustre/effect.{type Effect}
import spring

pub fn main() -> Nil {
  gleeunit.main()
}

@external(javascript, "./fake_ffi.mjs", "page")
fn page(rows: List(#(String, Float, Float, Bool))) -> Nil

fn perform(effect: Effect(msg), dispatch: fn(msg) -> Nil) -> Nil {
  effect.perform(
    effect,
    dispatch,
    fn(_, _) { Nil },
    fn(_) { Nil },
    fn() { panic },
    fn(_, _) { Nil },
    fn(_, _) { Nil },
    fn(_) { Nil },
  )
}

fn frames(effect: Effect(Float)) -> List(Float) {
  let seen = new_log()
  perform(effect, fn(now) { log(seen, now) })
  read(seen)
}

@external(javascript, "./log_ffi.mjs", "new_log")
fn new_log() -> Log

@external(javascript, "./log_ffi.mjs", "log")
fn log(log: Log, value: Float) -> Nil

@external(javascript, "./log_ffi.mjs", "read")
fn read(log: Log) -> List(Float)

type Log

fn moving(last_frame) {
  Motion(
    ..listkit.no_motion(),
    springs: dict.from_list([#(1, spring.new(0.0, 1.0))]),
    last_frame:,
  )
}

pub fn measuring_skips_leaving_slots_and_removes_shifts_test() {
  page([
    #("1", 10.0, 40.0, False),
    #("2", 55.0, 40.0, False),
    #("3", 90.0, 40.0, True),
    #("x", 0.0, 1.0, False),
  ])
  listkit_client.measure_slots(
    dict.from_list([#(2, spring.Spring(5.0, 0.0, 0.0))]),
  )
  |> should.equal([Slot(1, 10.0, 40.0), Slot(2, 50.0, 40.0)])
}

pub fn the_frame_loop_starts_only_once_test() {
  page([])
  let #(started, first) =
    listkit_client.ensure_frame_loop(moving(None), fn(now) { now })
  started.last_frame |> should.equal(Some(-1.0))
  frames(first) |> should.equal([16.0])
  let #(_, second) = listkit_client.ensure_frame_loop(started, fn(now) { now })
  frames(second) |> should.equal([])
}

pub fn nothing_moving_asks_for_no_frames_test() {
  page([])
  let #(motion, effect) =
    listkit_client.ensure_frame_loop(listkit.no_motion(), fn(now) { now })
  motion.last_frame |> should.equal(None)
  frames(effect) |> should.equal([])
  let #(_, after_tick) =
    listkit_client.tick(moving(Some(0.0)), 16.0, fn(now) { now }, fn(id) { id })
  frames(after_tick) |> should.equal([16.0])
}
