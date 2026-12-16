//// The universal half of the page: model, messages and view. This module is rendered by the server (Erlang) into the initial HTML and hydrated by the client (JavaScript), so it must stay free of target-specific code — the update loop's effects live in the client.

import gleam/dynamic/decode.{type Decoder}
import gleam/int
import gleam/json.{type Json}
import gleam/list
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import lustre/event
import shared.{type Greeting, type RpcError, type Thing}

pub type Model {
  Model(count: Int, busy: Bool, status: String)
}

pub type Message {
  // The form's fields as name/value pairs: with JavaScript `on_submit` supplies these from `FormData`, without it the browser posts them url-encoded and the server parses the same shape.
  UserSubmittedForm(List(#(String, String)))
  ThingReturned(Result(Thing, RpcError))
  GreetReturned(Thing, Result(Greeting, RpcError))
}

/// The model both sides agree on: the server renders `view(initial_model())`, serialises it into the page, and the client hydrates from that JSON, so the first client render matches the server HTML exactly.
pub fn initial_model() -> Model {
  Model(
    count: 0,
    busy: False,
    status: "Click the button to call ThingFunc on the server.",
  )
}

/// Read the counter out of submitted form fields, falling back when it's missing or not an integer — form data is untrusted input on both paths.
pub fn count_from_fields(
  fields: List(#(String, String)),
  fallback: Int,
) -> Int {
  case list.key_find(fields, "count") {
    Ok(value) ->
      case int.parse(value) {
        Ok(count) -> count
        Error(_) -> fallback
      }
    Error(_) -> fallback
  }
}

/// The status line shown after both RPCs succeed, shared by the client `update` and the no-JavaScript form handler so the two paths can never drift apart textually.
pub fn status_text(thing: Thing, greeting: Greeting) -> String {
  "You have clicked the button "
  <> int.to_string(thing.b)
  <> " times (server replied: "
  <> thing.a
  <> ") Server also says: "
  <> greeting.message
}

pub fn view(model: Model) -> Element(Message) {
  html.div([], [
    html.h1([], [html.text("sup")]),
    html.p([], [html.text(model.status)]),
    // Progressive enhancement: a real form first. With JavaScript, `on_submit` prevents the native post and the client runs the RPC effects instead; without, the browser posts `count` to `/increment` and the server re-renders this same view with the new model.
    html.form(
      [
        attribute.method("post"),
        attribute.action("/increment"),
        event.on_submit(UserSubmittedForm),
      ],
      [
        html.input([
          attribute.type_("hidden"),
          attribute.name("count"),
          attribute.value(int.to_string(model.count)),
        ]),
        html.button(
          [attribute.type_("submit"), attribute.disabled(model.busy)],
          [html.text("Click me")],
        ),
      ],
    ),
  ])
}

pub fn model_to_json(model: Model) -> Json {
  json.object([
    #("count", json.int(model.count)),
    #("busy", json.bool(model.busy)),
    #("status", json.string(model.status)),
  ])
}

pub fn model_decoder() -> Decoder(Model) {
  use count <- decode.field("count", decode.int)
  use busy <- decode.field("busy", decode.bool)
  use status <- decode.field("status", decode.string)
  decode.success(Model(count:, busy:, status:))
}
