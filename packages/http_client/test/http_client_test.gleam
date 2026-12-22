import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/http/response
import gleam/int
import gleam/result
import gleam/string
import gleeunit
import gleeunit/should
import http_client
import mist

pub fn main() -> Nil {
  gleeunit.main()
}

// Answers with the method, the content type, and the body it was sent, so a test can see all 3.
fn echo_server() -> Int {
  let port = process.new_subject()
  let assert Ok(_) =
    mist.new(fn(req: request.Request(mist.Connection)) {
      let assert Ok(read) = mist.read_body(req, 10_000)
      let content_type =
        result.unwrap(request.get_header(req, "content-type"), "-")
      let assert Ok(body) = bit_array.to_string(read.body)
      let text =
        string.join(
          [http.method_to_string(req.method), content_type, body],
          "|",
        )
      response.new(case req.path {
        "/missing" -> 404
        _ -> 200
      })
      |> response.set_body(mist.Bytes(bytes_tree.from_string(text)))
    })
    |> mist.port(0)
    |> mist.after_start(fn(bound, _, _) { process.send(port, bound) })
    |> mist.start
  let assert Ok(bound) = process.receive(port, 1000)
  bound
}

fn url(path: String) -> String {
  "http://127.0.0.1:" <> int.to_string(echo_server()) <> path
}

pub fn get_and_post_reach_the_server_test() {
  http_client.get(url("/"))
  |> result.map(fn(reply) { reply.status })
  |> should.equal(Ok(200))
  http_client.post_json(url("/"), "{\"a\":1}")
  |> should.equal(
    Ok(http_client.Response(200, "POST|application/json|{\"a\":1}")),
  )
}

pub fn an_error_status_is_still_a_response_test() {
  http_client.get(url("/missing"))
  |> result.map(fn(reply) { reply.status })
  |> should.equal(Ok(404))
}

pub fn bad_requests_are_errors_test() {
  http_client.get("not a url") |> should.equal(Error("invalid URL: not a url"))
  // Nothing listens on port 1.
  http_client.get("http://127.0.0.1:1/") |> should.be_error
}
