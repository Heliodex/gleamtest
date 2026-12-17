//// The universal half of the page: model, messages and view. This module is rendered by the server (Erlang) into the initial HTML and hydrated by the client (JavaScript), so it must stay free of target-specific code — the update loop's effects live in the client.

import gleam/dict.{type Dict}
import gleam/dynamic/decode.{type Decoder}
import gleam/float
import gleam/int
import gleam/json.{type Json}
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import lustre/attribute
import lustre/element.{type Element, none}
import lustre/element/html
import lustre/element/keyed
import lustre/event
import shared.{type RpcError, type Todo, type TodoList}
import spring.{type Spring}

pub type Model {
  Model(
    todos: List(Todo),
    draft: String,
    busy: Bool,
    error: Option(String),
    motion: Motion,
  )
}

/// Client-only animation state. It is never serialised: the server always renders every todo fully settled, and a freshly hydrated client starts with nothing in flight.
pub type Motion {
  Motion(
    /// One spring per todo that is entering (0 → 1) or leaving (→ 0). Todos without a spring are at rest, fully shown.
    springs: Dict(Int, Spring),
    /// Todos the server has already deleted but which are still animating out, with the index they were removed from so they shrink in place.
    leaving: List(#(Int, Todo)),
    /// Vertical offsets in px, one spring per todo being nudged out of the way of a drag or easing into its new place after a drop. At rest at 0 they are dropped.
    shifts: Dict(Int, Spring),
    /// The reorder in progress, if any.
    drag: Option(Drag),
    /// Timestamp of the previous animation frame, or `None` when no frame loop is running.
    last_frame: Option(Float),
  )
}

/// A todo's slot as measured on screen when a drag starts. Heights include the gap below each card, so shifting a neighbour by the dragged slot's height lands it exactly in the vacated spot.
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

pub fn no_motion() -> Motion {
  Motion(
    springs: dict.new(),
    leaving: [],
    shifts: dict.new(),
    drag: None,
    last_frame: None,
  )
}

pub type Message {
  UserTypedTitle(String)
  // Form submissions carry their fields as name/value pairs on both paths: with JavaScript `on_submit` supplies them from `FormData`, without it the browser posts them url-encoded and the server parses the same shape.
  UserSubmittedAddForm(List(#(String, String)))
  UserSubmittedToggleForm(List(#(String, String)))
  UserSubmittedDeleteForm(List(#(String, String)))
  TodoListReturned(Result(TodoList, RpcError))
  /// A `requestAnimationFrame` tick, carrying its timestamp in milliseconds.
  AnimationFrame(Float)
  /// Pointer pressed on a todo's drag handle, at this clientY.
  UserPressedHandle(id: Int, y: Float)
  /// Arrow key on a focused handle: -1 moves the todo up, 1 down.
  UserNudgedHandle(id: Int, delta: Int)
  // The rest are raised by the client's own effects, never by the view.
  /// Slots measured after a handle press; the drag can start.
  DragMeasured(id: Int, y: Float, slots: List(Slot))
  /// Slots measured after an arrow key; the move can animate.
  NudgeMeasured(id: Int, delta: Int, slots: List(Slot))
  PointerMoved(y: Float)
  PointerReleased
}

/// The model both sides agree on when there is nothing server-side to show: the server renders `view(model_with_todos(todos))` from its store, serialises that model into the page, and the client hydrates from the JSON.
pub fn initial_model() -> Model {
  Model(todos: [], draft: "", busy: False, error: None, motion: no_motion())
}

pub fn model_with_todos(todos: List(Todo)) -> Model {
  Model(..initial_model(), todos:)
}

/// Read an integer field out of submitted form data, falling back when it's missing or not an integer — form data is untrusted input on both paths.
pub fn field_int(
  fields: List(#(String, String)),
  name: String,
  fallback: Int,
) -> Int {
  case list.key_find(fields, name) {
    Ok(value) ->
      case int.parse(value) {
        Ok(parsed) -> parsed
        Error(_) -> fallback
      }
    Error(_) -> fallback
  }
}

/// Read a string field out of submitted form data, falling back to `""`.
pub fn field_string(fields: List(#(String, String)), name: String) -> String {
  list.key_find(fields, name) |> result.unwrap("")
}

pub fn view(model: Model) -> Element(Message) {
  // `is-dragging` is derived from the model rather than toggled on the
  // document element: the drag state already lives here, so the class can
  // never disagree with it. The root also carries the drag's pointer
  // handlers, but only while a drag is active — attached then, they see
  // every move that bubbles up from the list; unattached, ordinary
  // pointer movement dispatches nothing.
  let root_attrs = [
    attribute.classes([
      #("app", True),
      #("is-dragging", option.is_some(model.motion.drag)),
    ]),
    ..case model.motion.drag {
      None -> []
      Some(_) -> [
        pointer_move_handler(),
        pointer_release_handler("pointerup"),
        pointer_release_handler("pointercancel"),
      ]
    }
  ]
  html.div(root_attrs, [
    html.h1([], [html.text("Gleam Tasks")]),
    case model.error {
      Some(error) -> html.p([attribute.class("error")], [html.text(error)])
      None -> none()
    },
    html.form(
      [
        attribute.class("add-form"),
        attribute.method("post"),
        attribute.action("/todos/add"),
        event.on_submit(UserSubmittedAddForm),
      ],
      [
        html.input([
          attribute.type_("text"),
          attribute.name("title"),
          attribute.placeholder("What needs doing?"),
          attribute.value(model.draft),
          event.on_input(UserTypedTitle),
        ]),
        html.button(
          [attribute.type_("submit"), attribute.disabled(model.busy)],
          [html.text("Add")],
        ),
      ],
    ),
    case displayed_todos(model) {
      [] ->
        html.p([attribute.class("empty")], [
          html.text("No tasks yet. Add one above!"),
        ])
      todos ->
        // Keyed by id so the runtime moves and removes the right DOM nodes when todos come and go mid-animation.
        keyed.ul(
          [attribute.class("todo-list")],
          list.map(todos, fn(entry) {
            let #(task, leaving) = entry
            #(int.to_string(task.id), view_slot(model, task, leaving))
          }),
        )
    },
  ])
}

/// The live todos with any still-animating deleted ones spliced back in where they were, each flagged with whether it is leaving.
fn displayed_todos(model: Model) -> List(#(Todo, Bool)) {
  let live = list.map(model.todos, fn(task) { #(task, False) })
  model.motion.leaving
  |> list.sort(fn(a, b) { int.compare(a.0, b.0) })
  |> list.fold(live, fn(acc, entry) {
    let #(index, task) = entry
    let #(before, after) = list.split(acc, index)
    list.flatten([before, [#(task, True)], after])
  })
}

/// Each todo sits in a slot whose height, opacity and scale follow its spring. Height collapses through a one-row grid whose track goes from `0fr` to `1fr`, which animates the auto height without measuring the DOM. Opacity and height clamp to the 0–1 range; scale and lift use the raw position so the spring's overshoot reads as a small bounce.
fn view_slot(model: Model, task: Todo, leaving: Bool) -> Element(Message) {
  let motion_style = case dict.get(model.motion.springs, task.id) {
    Error(_) -> []
    Ok(spring) -> {
      let p = spring.position
      let shown = float.clamp(p, min: 0.0, max: 1.0)
      [
        attribute.style("grid-template-rows", float.to_string(shown) <> "fr"),
        attribute.style("opacity", float.to_string(shown)),
        attribute.style(
          "--scale",
          float.to_string(0.94 +. 0.06 *. float.max(p, 0.0)),
        ),
        attribute.style(
          "--lift",
          float.to_string({ 1.0 -. p } *. -10.0) <> "px",
        ),
      ]
    }
  }

  // The dragged todo follows the pointer 1:1; everything else rides its shift spring. The transform sits on the slot itself, since the slot clips its own contents.
  let #(dragging, offset) = case model.motion.drag {
    Some(drag) if drag.id == task.id -> #(True, drag.current_y -. drag.start_y)
    _ -> #(
      False,
      dict.get(model.motion.shifts, task.id)
        |> result.map(fn(s) { s.position })
        |> result.unwrap(0.0),
    )
  }
  let shift_style = case offset == 0.0 {
    True -> []
    False -> [
      attribute.style(
        "transform",
        "translateY(" <> float.to_string(offset) <> "px)",
      ),
    ]
  }

  html.li(
    [
      attribute.class("todo-slot"),
      attribute.classes([#("todo-slot--dragging", dragging)]),
      attribute.data("id", int.to_string(task.id)),
      attribute.aria_hidden(leaving),
      ..list.append(motion_style, shift_style)
    ],
    // The unpadded inner box is what the grid track squeezes; the card's own padding, border and margin couldn't shrink below their fixed size.
    [
      html.div([attribute.class("todo-slot__inner")], [
        view_todo(model.busy || leaving, task, position(model.todos, task.id)),
      ]),
    ],
  )
}

/// The drag handle. Pointer drags reorder freely; ArrowUp/ArrowDown on the focused handle move one place, so reordering works from the keyboard too. Without JavaScript it does nothing.
fn view_handle(busy: Bool, task: Todo) -> Element(Message) {
  let on_press =
    event.advanced("pointerdown", {
      use button <- decode.field("button", decode.int)
      use y <- decode.field("clientY", number_decoder())
      case button, busy {
        0, False ->
          decode.success(event.handler(
            UserPressedHandle(task.id, y),
            prevent_default: True,
            stop_propagation: False,
          ))
        _, _ -> decode.failure(event.handler(PointerReleased, False, False), "")
      }
    })

  let on_key =
    event.advanced("keydown", {
      use key <- decode.field("key", decode.string)
      case key, busy {
        "ArrowUp", False ->
          decode.success(event.handler(
            UserNudgedHandle(task.id, -1),
            prevent_default: True,
            stop_propagation: False,
          ))
        "ArrowDown", False ->
          decode.success(event.handler(
            UserNudgedHandle(task.id, 1),
            prevent_default: True,
            stop_propagation: False,
          ))
        _, _ -> decode.failure(event.handler(PointerReleased, False, False), "")
      }
    })

  html.button(
    [
      attribute.type_("button"),
      attribute.class("todo__handle"),
      attribute.aria_label("Reorder “" <> task.title <> "” (arrow keys)"),
      on_press,
      on_key,
    ],
    [
      // Six-dot grip.
      html.span([attribute.attribute("aria-hidden", "true")], [
        html.text("⠿"),
      ]),
    ],
  )
}

/// Pointer movement while dragging, reported to the root so moves anywhere
/// over the app — not just over the handle — move the dragged todo. A move
/// with no button held means the release happened outside the app, so it
/// ends the drag rather than moving anything.
fn pointer_move_handler() -> attribute.Attribute(Message) {
  event.advanced("pointermove", {
    use y <- decode.field("clientY", number_decoder())
    use buttons <- decode.field("buttons", decode.int)
    decode.success(event.handler(
      case buttons {
        0 -> PointerReleased
        _ -> PointerMoved(y)
      },
      prevent_default: False,
      stop_propagation: False,
    ))
  })
}

fn pointer_release_handler(name: String) -> attribute.Attribute(Message) {
  event.advanced(
    name,
    decode.success(event.handler(
      PointerReleased,
      prevent_default: False,
      stop_propagation: False,
    )),
  )
}

/// Pointer coordinates are integers in some browsers and fractional in others; on JavaScript both are just numbers, but the decoder must accept either.
fn number_decoder() -> Decoder(Float) {
  decode.one_of(decode.float, [decode.map(decode.int, int.to_float)])
}

/// A todo's index among the live todos and how many there are; a leaving todo gets `None`.
fn position(todos: List(Todo), id: Int) -> Option(#(Int, Int)) {
  todos
  |> list.index_map(fn(task, index) { #(task.id, index) })
  |> list.key_find(id)
  |> result.map(fn(index) { #(index, list.length(todos)) })
  |> option.from_result
}

/// Up/down buttons: the reordering path for browsers without JavaScript. Each is a submit button whose own name/value supplies the target index, so one form serves both directions. The page's inline `js` class hides them (and shows the drag handle instead) before first paint whenever JavaScript runs.
fn view_move_buttons(
  busy: Bool,
  task: Todo,
  position: Option(#(Int, Int)),
) -> Element(Message) {
  let #(index, count) = option.unwrap(position, #(0, 0))
  let button = fn(label, symbol, target, enabled) {
    html.button(
      [
        attribute.type_("submit"),
        attribute.name("index"),
        attribute.value(int.to_string(target)),
        attribute.aria_label(label <> " “" <> task.title <> "”"),
        attribute.disabled(busy || !enabled),
      ],
      [html.text(symbol)],
    )
  }

  html.form(
    [
      attribute.class("todo__move"),
      attribute.method("post"),
      attribute.action("/todos/move"),
    ],
    [
      html.input([
        attribute.type_("hidden"),
        attribute.name("id"),
        attribute.value(int.to_string(task.id)),
      ]),
      button("Move up", "▲", index - 1, option.is_some(position) && index > 0),
      button(
        "Move down",
        "▼",
        index + 1,
        option.is_some(position) && index < count - 1,
      ),
    ],
  )
}

fn view_todo(
  busy: Bool,
  task: Todo,
  position: Option(#(Int, Int)),
) -> Element(Message) {
  let item_class = case task.done {
    True -> "todo todo--done"
    False -> "todo"
  }
  let toggle_label = case task.done {
    True -> "Undo"
    False -> "Done"
  }

  html.div([attribute.class(item_class)], [
    view_handle(busy, task),
    view_move_buttons(busy, task, position),
    html.span([attribute.class("todo__title")], [
      html.text(task.title),
    ]),
    html.div([attribute.class("todo__actions")], [
      html.form(
        [
          attribute.method("post"),
          attribute.action("/todos/toggle"),
          event.on_submit(UserSubmittedToggleForm),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name("id"),
            attribute.value(int.to_string(task.id)),
          ]),
          html.button([attribute.type_("submit"), attribute.disabled(busy)], [
            html.text(toggle_label),
          ]),
        ],
      ),
      html.form(
        [
          attribute.method("post"),
          attribute.action("/todos/delete"),
          event.on_submit(UserSubmittedDeleteForm),
        ],
        [
          html.input([
            attribute.type_("hidden"),
            attribute.name("id"),
            attribute.value(int.to_string(task.id)),
          ]),
          html.button(
            [
              attribute.type_("submit"),
              attribute.class("todo__delete"),
              attribute.disabled(busy),
            ],
            [html.text("Delete")],
          ),
        ],
      ),
    ]),
  ])
}

pub fn model_to_json(model: Model) -> Json {
  json.object([
    #("todos", json.array(model.todos, shared.todo_to_json)),
    #("draft", json.string(model.draft)),
    #("busy", json.bool(model.busy)),
    #("error", json.nullable(model.error, json.string)),
  ])
}

pub fn model_decoder() -> Decoder(Model) {
  use todos <- decode.field("todos", decode.list(shared.todo_decoder()))
  use draft <- decode.field("draft", decode.string)
  use busy <- decode.field("busy", decode.bool)
  use error <- decode.field("error", decode.optional(decode.string))
  decode.success(Model(todos:, draft:, busy:, error:, motion: no_motion()))
}
