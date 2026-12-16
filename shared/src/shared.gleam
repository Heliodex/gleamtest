//// Types and wire codecs shared by the client (JavaScript) and the server (Erlang).
////
//// This module must stay target-agnostic: it is compiled to JavaScript for the client and to Erlang for the server. Anything that only exists on one target (fetch, mist) lives in that side's package.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}

/// A remote function: the Gleam analogue of `goweb`'s `RemoteFunc[ReqType, ResType]`.
///
/// The type parameters tie a request type to its response type, and the codec functions/decoder are bundled with the endpoint, so the client and the server cannot disagree about what goes over the wire without a compile error on one side or the other. Decoding with the bundled decoder also replaces `goweb`'s `Validate()` — a payload of the wrong shape is rejected before the callback ever sees it.
pub type RemoteFunc(req, res) {
  RemoteFunc(
    name: String,
    request_to_json: fn(req) -> Json,
    request_decoder: Decoder(req),
    response_to_json: fn(res) -> Json,
    response_decoder: Decoder(res),
  )
}

/// Errors from a remote call, shared so result messages carrying them can be defined alongside the universal view (see the `page` module).
pub type RpcError {
  NetworkError(String)
  BadStatus(Int, String)
  DecodeError(String)
}

/// Input/output of `thing_func` — the analogue of the `Thing` struct in `goweb/shared/functions.go`.
pub type Thing {
  Thing(a: String, b: Int)
}

pub fn thing_to_json(thing: Thing) -> Json {
  json.object([
    #("a", json.string(thing.a)),
    #("b", json.int(thing.b)),
  ])
}

pub fn thing_decoder() -> Decoder(Thing) {
  use a <- decode.field("a", decode.string)
  use b <- decode.field("b", decode.int)
  decode.success(Thing(a:, b:))
}

/// The analogue of `goweb`'s `shared.ThingFunc`. A function rather than a constant because Gleam constants cannot hold function values.
pub fn thing_func() -> RemoteFunc(Thing, Thing) {
  RemoteFunc(
    name: "ThingFunc",
    request_to_json: thing_to_json,
    request_decoder: thing_decoder(),
    response_to_json: thing_to_json,
    response_decoder: thing_decoder(),
  )
}

/// Request type of `greet_func`, deliberately different from its response type so the `RemoteFunc(req, res)` tying is exercised.
pub type Person {
  Person(name: String, age: Int)
}

/// Response type of `greet_func`.
pub type Greeting {
  Greeting(message: String)
}

pub fn person_to_json(person: Person) -> Json {
  json.object([
    #("name", json.string(person.name)),
    #("age", json.int(person.age)),
  ])
}

pub fn person_decoder() -> Decoder(Person) {
  use name <- decode.field("name", decode.string)
  use age <- decode.field("age", decode.int)
  decode.success(Person(name:, age:))
}

pub fn greeting_to_json(greeting: Greeting) -> Json {
  json.object([#("message", json.string(greeting.message))])
}

pub fn greeting_decoder() -> Decoder(Greeting) {
  use message <- decode.field("message", decode.string)
  decode.success(Greeting(message:))
}

/// A second endpoint, showing the per-endpoint cost in `shared`: two types, an encoder/decoder pair per type, and this constructor. Nothing here is endpoint-specific machinery — it is all data for the generic client/server wrappers.
pub fn greet_func() -> RemoteFunc(Person, Greeting) {
  RemoteFunc(
    name: "Greet",
    request_to_json: person_to_json,
    request_decoder: person_decoder(),
    response_to_json: greeting_to_json,
    response_decoder: greeting_decoder(),
  )
}
