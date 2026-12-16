import gleam/json
import gleam/string
import gleeunit
import gleeunit/should
import lustre/element
import page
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

pub fn page_model_round_trip_test() {
  let model = page.initial_model()

  model
  |> page.model_to_json
  |> json.to_string
  |> json.parse(page.model_decoder())
  |> should.equal(Ok(model))
}

pub fn page_view_renders_initial_status_test() {
  // This is the HTML the server emits before any JavaScript runs, and what the client hydrates against.
  let html = element.to_string(page.view(page.initial_model()))

  string.contains(html, "Click the button to call ThingFunc on the server.")
  |> should.be_true()
  string.contains(html, "Click me") |> should.be_true()
  string.contains(html, "action=\"/increment\"") |> should.be_true()
}

pub fn count_from_fields_test() {
  page.count_from_fields([#("count", "41")], 0) |> should.equal(41)
  page.count_from_fields([#("count", "banana")], 7) |> should.equal(7)
  page.count_from_fields([], 7) |> should.equal(7)
}

pub fn status_text_test() {
  page.status_text(
    Thing(a: "Hello processed", b: 42),
    Greeting(message: "Hello, Gleam! You are 42 years old."),
  )
  |> should.equal(
    "You have clicked the button 42 times (server replied: Hello processed) Server also says: Hello, Gleam! You are 42 years old.",
  )
}
