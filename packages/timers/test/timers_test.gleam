import gleam/javascript/promise.{type Promise}
import gleeunit
import gleeunit/should
import lustre/effect.{type Effect}
import timers

pub fn main() -> Nil {
  gleeunit.main()
}

@external(javascript, "./counter_ffi.mjs", "reset")
fn reset() -> Nil

@external(javascript, "./counter_ffi.mjs", "bump")
fn bump() -> Nil

@external(javascript, "./counter_ffi.mjs", "count")
fn count() -> Int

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

pub fn a_timeout_fires_once_test() -> Promise(Nil) {
  reset()
  let _cancel = timers.set_timeout(5, bump)
  use _ <- promise.map(promise.wait(40))
  count() |> should.equal(1)
}

pub fn a_cancelled_timeout_never_fires_test() -> Promise(Nil) {
  reset()
  let cancel = timers.set_timeout(5, bump)
  cancel()
  use _ <- promise.map(promise.wait(40))
  count() |> should.equal(0)
}

pub fn an_interval_repeats_until_cancelled_test() -> Promise(Nil) {
  reset()
  let cancel = timers.set_interval(5, bump)
  use _ <- promise.await(promise.wait(60))
  cancel()
  let seen = count()
  { seen > 1 } |> should.be_true
  use _ <- promise.map(promise.wait(40))
  count() |> should.equal(seen)
}

pub fn the_effect_dispatches_its_message_test() -> Promise(Nil) {
  promise.new(fn(resolve) {
    perform(timers.every(5, "tick"), fn(message) {
      message |> should.equal("tick")
      resolve(Nil)
    })
  })
}
