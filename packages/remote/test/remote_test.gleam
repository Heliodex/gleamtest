import gleam/json
import gleeunit
import gleeunit/should
import remote

pub fn main() -> Nil {
  gleeunit.main()
}

fn round_trip(codec: remote.Codec(a), value: a) -> Result(a, json.DecodeError) {
  value |> codec.to_json |> json.to_string |> json.parse(codec.decoder)
}

pub fn field_codecs_round_trip_test() {
  let text =
    remote.string_field_codec("name", fn(value) { value }, fn(value) { value })
  let number =
    remote.int_field_codec("id", fn(value) { value }, fn(value) { value })
  let list =
    remote.list_field_codec("ids", number, fn(value) { value }, fn(value) {
      value
    })
  round_trip(text, "a \"quoted\" name") |> should.equal(Ok("a \"quoted\" name"))
  round_trip(number, 7) |> should.equal(Ok(7))
  round_trip(list, [1, 2]) |> should.equal(Ok([1, 2]))
}

pub fn empty_codec_encodes_an_empty_object_test() {
  let codec = remote.empty_codec(Nil)
  json.to_string(codec.to_json(Nil)) |> should.equal("{}")
  round_trip(codec, Nil) |> should.equal(Ok(Nil))
}

pub fn a_wrong_shape_is_rejected_test() {
  let number =
    remote.int_field_codec("id", fn(value) { value }, fn(value) { value })
  json.parse("{\"id\":\"7\"}", number.decoder) |> should.be_error
  json.parse("{}", number.decoder) |> should.be_error
}
