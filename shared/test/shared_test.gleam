import gleam/json
import gleeunit
import gleeunit/should
import shared.{Greeting, Person, Thing}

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
  // The decoder bundled in the RemoteFunc is the validation step: a payload with `b` as a string must not reach either callback.
  "{\"a\":\"Hello\",\"b\":\"not a number\"}"
  |> json.parse(shared.thing_func().request_decoder)
  |> should.be_error()
}

pub fn thing_decoder_rejects_missing_field_test() {
  "{\"a\":\"Hello\"}"
  |> json.parse(shared.thing_func().response_decoder)
  |> should.be_error()
}

pub fn greet_round_trip_test() {
  let person = Person(name: "Gleam", age: 30)
  let greeting = Greeting(message: "Hello, Gleam! You are 30 years old.")

  person
  |> shared.person_to_json
  |> json.to_string
  |> json.parse(shared.greet_func().request_decoder)
  |> should.equal(Ok(person))

  greeting
  |> shared.greeting_to_json
  |> json.to_string
  |> json.parse(shared.greet_func().response_decoder)
  |> should.equal(Ok(greeting))
}

pub fn greet_decoder_rejects_wrong_types_test() {
  "{\"name\":\"Gleam\",\"age\":\"thirty\"}"
  |> json.parse(shared.greet_func().request_decoder)
  |> should.be_error()

  "{\"message\":42}"
  |> json.parse(shared.greet_func().response_decoder)
  |> should.be_error()
}
