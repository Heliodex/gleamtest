//// Browser timers for Gleam clients, where Plinth provides no interval or timeout binding. The cancel functions keep a timer from firing again.

import lustre/effect.{type Effect}

@external(javascript, "./timers_ffi.mjs", "setInterval")
fn set_interval_(milliseconds: Int, callback: fn() -> Nil) -> fn() -> Nil

@external(javascript, "./timers_ffi.mjs", "setTimeout")
fn set_timeout_(milliseconds: Int, callback: fn() -> Nil) -> fn() -> Nil

/// Call `callback` every `milliseconds`, returning a function that cancels the interval.
pub fn set_interval(milliseconds: Int, callback: fn() -> Nil) -> fn() -> Nil {
  set_interval_(milliseconds, callback)
}

/// Call `callback` once after `milliseconds`, returning a function that cancels the timeout.
pub fn set_timeout(milliseconds: Int, callback: fn() -> Nil) -> fn() -> Nil {
  set_timeout_(milliseconds, callback)
}

/// Dispatch `message` every `milliseconds` for the lifetime of the app, for polling effects registered once at init. The interval is never cancelled, so use it for app-lifetime polling only.
pub fn every(milliseconds: Int, message: msg) -> Effect(msg) {
  effect.from(fn(dispatch) {
    let _cancel = set_interval(milliseconds, fn() { dispatch(message) })
    Nil
  })
}
