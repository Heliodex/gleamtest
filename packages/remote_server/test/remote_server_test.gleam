import gleam/bytes_tree
import gleam/erlang/process
import gleam/http/response
import gleam/int
import gleeunit
import gleeunit/should
import http_client
import mist
import remote
import rpc_server

pub fn main() -> Nil {
  gleeunit.main()
}

fn name_func(name: String) -> remote.RemoteFunc(String, String) {
  let codec =
    remote.string_field_codec("name", fn(value) { value }, fn(value) { value })
  remote.RemoteFunc(name:, request: codec, response: codec)
}

fn serve() -> Int {
  let routes = [
    rpc_server.route(name_func("greet"), fn(name) { "Hello, " <> name }),
    rpc_server.route_result(name_func("fail"), fn(_) { Error("store broke") }),
    rpc_server.route_checked(
      name_func("checked"),
      fn(name) {
        case name {
          "" -> Error("Name needed")
          _ -> Ok(name <> "!")
        }
      },
      fn(name) { Ok(name) },
    ),
  ]
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req) {
      case rpc_server.dispatch(routes, req) {
        Ok(reply) -> reply
        Error(Nil) ->
          response.new(404) |> response.set_body(mist.Bytes(bytes_tree.new()))
      }
    })
    |> mist.port(0)
    |> mist.after_start(fn(bound, _, _) { process.send(port, bound) })
    |> mist.start
  let assert Ok(bound) = process.receive(port, 1000)
  bound
}

fn call(path: String, body: String) {
  let url = "http://127.0.0.1:" <> int.to_string(serve()) <> path
  let assert Ok(reply) = http_client.post_json(url, body)
  #(reply.status, reply.body)
}

pub fn a_call_runs_the_callback_test() {
  call("/api/greet", "{\"name\":\"Jo\"}")
  |> should.equal(#(200, "{\"name\":\"Hello, Jo\"}"))
}

pub fn a_malformed_payload_never_reaches_the_callback_test() {
  call("/api/greet", "{\"name\":1}").0 |> should.equal(400)
  call("/api/greet", "not json").0 |> should.equal(400)
}

pub fn a_refusal_is_422_and_a_failure_is_500_test() {
  call("/api/checked", "{\"name\":\"\"}")
  |> should.equal(#(422, "\"Name needed\""))
  // The callback gets what the check returned.
  call("/api/checked", "{\"name\":\"Jo\"}")
  |> should.equal(#(200, "{\"name\":\"Jo!\"}"))
  call("/api/fail", "{\"name\":\"Jo\"}")
  |> should.equal(#(500, "\"store broke\""))
}

pub fn an_unknown_path_is_left_to_the_caller_test() {
  call("/api/nope", "{}").0 |> should.equal(404)
}
