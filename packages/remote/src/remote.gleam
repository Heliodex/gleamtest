//// Typed remote functions shared by a Gleam client and server, with codecs bundled per endpoint.
////
//// A RemoteFunc value ties a request type to its response type, so the client and the server cannot disagree about the wire shape without a compile error on 1 side or the other.

import gleam/dynamic/decode.{type Decoder}
import gleam/json.{type Json}

/// A remote function: the Gleam analogue of `goweb`'s `RemoteFunc[ReqType, ResType]`.
///
/// The type parameters tie a request type to its response type, and the codec functions/decoder are bundled with the endpoint, so the client and the server cannot disagree about what goes over the wire without a compile error on one side or the other. Decoding with the bundled decoder also replaces `goweb`'s `Validate()` – a payload of the wrong shape is rejected before the callback ever sees it.
pub type RemoteFunc(req, res) {
  RemoteFunc(name: String, request: Codec(req), response: Codec(res))
}

/// Errors from a remote call, shared so result messages carrying them can be defined alongside the universal view (see the `page` module).
pub type RpcError {
  NetworkError(String)
  /// The server refused the request as invalid, with its message. Answered with status 422.
  Refused(String)
  BadStatus(Int, String)
  DecodeError(String)
}

/// An encoder/decoder pair for one type, bundled so the two halves can never disagree about the wire shape. The combinators below build codecs for the common 1-field shapes, which covers most RPC payloads in 1 line each; genuinely rich records (like `Todo`) still write their pair out by hand.
pub type Codec(a) {
  Codec(to_json: fn(a) -> Json, decoder: Decoder(a))
}

/// Codec for a record wrapping a single string field.
pub fn string_field_codec(
  name: String,
  get: fn(a) -> String,
  make: fn(String) -> a,
) -> Codec(a) {
  Codec(
    to_json: fn(value) { json.object([#(name, json.string(get(value)))]) },
    decoder: {
      use field <- decode.field(name, decode.string)
      decode.success(make(field))
    },
  )
}

/// Codec for a record wrapping a single int field.
pub fn int_field_codec(
  name: String,
  get: fn(a) -> Int,
  make: fn(Int) -> a,
) -> Codec(a) {
  Codec(
    to_json: fn(value) { json.object([#(name, json.int(get(value)))]) },
    decoder: {
      use field <- decode.field(name, decode.int)
      decode.success(make(field))
    },
  )
}

/// Codec for a record wrapping a single list field, reusing an item codec.
pub fn list_field_codec(
  name: String,
  item: Codec(a),
  get: fn(b) -> List(a),
  make: fn(List(a)) -> b,
) -> Codec(b) {
  Codec(
    to_json: fn(value) {
      json.object([#(name, json.array(get(value), item.to_json))])
    },
    decoder: {
      use field <- decode.field(name, decode.list(item.decoder))
      decode.success(make(field))
    },
  )
}

/// Codec for a record with no fields, encoding as `{}`.
pub fn empty_codec(make: a) -> Codec(a) {
  Codec(to_json: fn(_) { json.object([]) }, decoder: decode.success(make))
}
