//// Browser timers for Gleam clients, over the timer bindings in Plinth's global module. The cancel functions keep a timer from firing again.

import lustre/effect.{type Effect}
import plinth/javascript/global

/// Call `callback` every `milliseconds`, returning a function that cancels the interval.
pub fn set_interval(milliseconds: Int, callback: fn() -> Nil) -> fn() -> Nil {
  let id = global.set_interval(milliseconds, callback)
  fn() { global.clear_interval(id) }
}

/// Call `callback` once after `milliseconds`, returning a function that cancels the timeout.
pub fn set_timeout(milliseconds: Int, callback: fn() -> Nil) -> fn() -> Nil {
  let id = global.set_timeout(milliseconds, callback)
  fn() { global.clear_timeout(id) }
}

/// Dispatch `message` every `milliseconds` for the lifetime of the app, for polling effects registered once at init. The interval is never cancelled, so use it for app-lifetime polling only.
pub fn every(milliseconds: Int, message: msg) -> Effect(msg) {
  effect.from(fn(dispatch) {
    let _cancel = set_interval(milliseconds, fn() { dispatch(message) })
    Nil
  })
}
