//// The browser half of listkit: DOM measurement, focus restoration, and the requestAnimationFrame loop, over Plinth and Lustre effects.

import gleam/dict.{type Dict}
import gleam/int
import gleam/javascript/array
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import listkit.{type Motion, type Slot, Motion, Slot}
import lustre/effect.{type Effect}
import plinth/browser/document
import plinth/browser/dom_rect
import plinth/browser/element
import plinth/browser/window
import spring.{type Spring}

/// Advance every spring by the real time since the last frame, drop settled ones, and keep the frame loop going only while anything is still moving.
pub fn tick(
  motion: Motion(item),
  now: Float,
  make_frame: fn(Float) -> msg,
  id_of: fn(item) -> Int,
) -> #(Motion(item), Effect(msg)) {
  let stepped = listkit.step(motion, now, id_of)
  case listkit.is_moving(stepped) {
    False -> #(stepped, effect.none())
    True -> #(stepped, next_frame(make_frame))
  }
}

/// Start the requestAnimationFrame loop if there is something to animate and it isn't already running.
pub fn ensure_frame_loop(
  motion: Motion(item),
  make_frame: fn(Float) -> msg,
) -> #(Motion(item), Effect(msg)) {
  case listkit.is_moving(motion), motion.last_frame {
    False, _ -> #(motion, effect.none())
    True, Some(_) -> #(motion, effect.none())
    // -1.0 marks "running, no timestamp yet"; the first tick uses a nominal frame.
    True, None -> #(
      Motion(..motion, last_frame: Some(-1.0)),
      next_frame(make_frame),
    )
  }
}

fn next_frame(make_frame: fn(Float) -> msg) -> Effect(msg) {
  effect.from(fn(dispatch) {
    let _ =
      window.request_animation_frame(fn(now) { dispatch(make_frame(now)) })
    Nil
  })
}

/// Measure every live todo slot through plinth, top to bottom. Rects include the slot's current translateY shift, so subtract the shift the model applied (from `shifts`) to get the resting layout the drag maths assumes. Measurement only happens when no drag is active, so shifts are the only transform in play.
pub fn measure_slots(shifts: Dict(Int, Spring)) -> List(Slot) {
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

pub fn measure(
  shifts: Dict(Int, Spring),
  to_message: fn(List(Slot)) -> msg,
) -> Effect(msg) {
  effect.from(fn(dispatch) { dispatch(to_message(measure_slots(shifts))) })
}

/// Moving a keyed node in the DOM can drop focus, so put it back on the handle once the new order has painted.
pub fn refocus_handle(id: Int) -> Effect(msg) {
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
