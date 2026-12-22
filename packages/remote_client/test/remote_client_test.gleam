import gleam/javascript/promise.{type Promise}
import gleeunit
import gleeunit/should
import lustre/effect.{type Effect}
import remote
import rpc_client

pub fn main() -> Nil {
  gleeunit.main()
}

@external(javascript, "./fake_ffi.mjs", "serve")
fn serve(status: Int, body: String) -> Nil

@external(javascript, "./fake_ffi.mjs", "last_request")
fn last_request() -> String

fn perform(effect: Effect(msg), dispatch: fn(msg) -> Nil) -> Nil {
  effect.perform(
    effect,
    dispatch,
    fn(_, _) { Nil },
    fn(_) { Nil },
    fn() { panic },
    fn(_, _) { Nil },
    fn(_, _) { Nil },
    fn(_) { Nil },
  )
}

fn func() -> remote.RemoteFunc(String, String) {
  let codec =
    remote.string_field_codec("name", fn(value) { value }, fn(value) { value })
  remote.RemoteFunc(name: "greet", request: codec, response: codec)
}

fn call(status: Int, body: String) -> Promise(Result(String, remote.RpcError)) {
  serve(status, body)
  use resolve <- promise.new
  perform(rpc_client.invoke(func(), "Jo", fn(result) { result }), resolve)
}

pub fn a_call_posts_the_request_and_decodes_the_reply_test() -> Promise(Nil) {
  use result <- promise.map(call(200, "{\"name\":\"Hello\"}"))
  result |> should.equal(Ok("Hello"))
  last_request()
  |> should.equal("POST http://app.test/api/greet {\"name\":\"Jo\"}")
}

pub fn a_422_is_a_refusal_test() -> Promise(Nil) {
  use result <- promise.map(call(422, "\"Name needed\""))
  result |> should.equal(Error(remote.Refused("Name needed")))
}

pub fn other_statuses_carry_their_body_test() -> Promise(Nil) {
  use result <- promise.map(call(500, "broke"))
  result |> should.equal(Error(remote.BadStatus(500, "broke")))
}

pub fn an_unreadable_reply_is_a_decode_error_test() -> Promise(Nil) {
  use result <- promise.map(call(200, "{}"))
  let assert Error(remote.DecodeError(_)) = result
  Nil
}

pub fn a_network_failure_keeps_its_cause_test() -> Promise(Nil) {
  use result <- promise.map(call(0, ""))
  result |> should.equal(Error(remote.NetworkError("TypeError: offline")))
}
