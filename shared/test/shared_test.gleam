import gleam/json
import gleeunit
import gleeunit/should
import shared.{Thing}

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn thing_round_trip_test() {
  let thing = Thing(a: "Hello", b: 42)

  thing
  |> shared.thing_to_json
  |> json.to_string
  |> json.parse(shared.thing_decoder())
  |> should.equal(Ok(thing))
}

pub fn thing_decoder_rejects_wrong_types_test() {
  // The decoder bundled in the RemoteFunc is the validation step: a
  // payload with `b` as a string must not reach either callback.
  "{\"a\":\"Hello\",\"b\":\"not a number\"}"
  |> json.parse(shared.thing_func().request_decoder)
  |> should.be_error()
}

pub fn thing_decoder_rejects_missing_field_test() {
  "{\"a\":\"Hello\"}"
  |> json.parse(shared.thing_func().response_decoder)
  |> should.be_error()
}
