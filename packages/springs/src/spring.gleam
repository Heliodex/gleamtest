//// A tiny damped spring, in plain Gleam so it compiles for both targets. The view reads `position` to style an element; the client's update loop advances springs once per animation frame with `step`.
////
//// Springs (rather than CSS easing curves) let an animation be retargeted mid-flight without a jump: deleting a todo that is still sliding in just flips its target to 0 and the current velocity carries over.

import gleam/float

pub type Spring {
  Spring(position: Float, velocity: Float, target: Float)
}

/// Stiffness and damping for a unit mass. These values settle in roughly 400ms with a small overshoot.
const stiffness = 260.0

const damping = 22.0

/// Largest physics substep, so a long frame (a background tab waking up) can't make the integration explode.
const max_substep = 0.008

const rest_threshold = 0.001

pub fn new(from: Float, to: Float) -> Spring {
  Spring(position: from, velocity: 0.0, target: to)
}

pub fn retarget(spring: Spring, to: Float) -> Spring {
  Spring(..spring, target: to)
}

/// Advance the spring by `dt` seconds (semi-implicit Euler, substepped).
pub fn step(spring: Spring, dt: Float) -> Spring {
  case dt <=. 0.0 {
    True -> spring
    False -> {
      let h = float.min(dt, max_substep)
      let force =
        stiffness
        *. { spring.target -. spring.position }
        -. damping
        *. spring.velocity
      let velocity = spring.velocity +. force *. h
      let position = spring.position +. velocity *. h
      step(Spring(..spring, position:, velocity:), dt -. h)
    }
  }
}

pub fn at_rest(spring: Spring) -> Bool {
  float.absolute_value(spring.target -. spring.position) <. rest_threshold
  && float.absolute_value(spring.velocity) <. rest_threshold
}
