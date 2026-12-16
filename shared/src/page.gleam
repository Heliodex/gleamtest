//// The universal half of the page: model, messages and view. This module is rendered by the server (Erlang) into the initial HTML and hydrated by the client (JavaScript), so it must stay free of target-specific code — the update loop's effects live in the client.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}
import lustre/attribute
import lustre/element.{type Element}
import lustre/element/html
import lustre/event
import shared.{type Greeting, type RpcError, type Thing}

pub type Model {
  Model(count: Int, busy: Bool, status: String)
}

pub type Message {
  UserClickedButton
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

pub fn view(model: Model) -> Element(Message) {
  html.div([], [
    html.h1([], [html.text("sup")]),
    html.p([], [html.text(model.status)]),
    html.button(
      [event.on_click(UserClickedButton), attribute.disabled(model.busy)],
      [html.text("Click me")],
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
