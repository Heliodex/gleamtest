//// A minimal HTTP client for Erlang servers, over `gleam_httpc`. `gleam_fetch` is JavaScript-only, so Gleam servers had no other way to call out over HTTP; this package fills that gap for server-to-server calls such as webhooks and loopback job delivery.

import gleam/http
import gleam/http/request
import gleam/httpc
import gleam/list
import gleam/result
import gleam/string

/// A completed HTTP response: a status code and the body as text.
pub type Response {
  Response(status: Int, body: String)
}

/// Make an HTTP request with a text body. The method is case-insensitive, TLS certificates are verified, and a 10 second overall timeout applies.
pub fn request(
  method: String,
  url: String,
  headers: List(#(String, String)),
  body: String,
) -> Result(Response, String) {
  use parsed_method <- result.try(
    http.parse_method(string.uppercase(method))
    |> result.replace_error("unsupported method: " <> method),
  )
  use base <- result.try(
    request.to(url) |> result.replace_error("invalid URL: " <> url),
  )
  let req =
    list.fold(headers, base, fn(req, header) {
      request.set_header(req, header.0, header.1)
    })
    |> request.set_method(parsed_method)
    |> request.set_body(body)
  case httpc.configure() |> httpc.timeout(10_000) |> httpc.dispatch(req) {
    Ok(reply) -> Ok(Response(status: reply.status, body: reply.body))
    Error(error) -> Error(string.inspect(error))
  }
}

/// Make a GET request with no body.
pub fn get(url: String) -> Result(Response, String) {
  request("GET", url, [], "")
}

/// Make a POST request with a JSON body.
pub fn post_json(url: String, json_body: String) -> Result(Response, String) {
  request("POST", url, [#("Content-Type", "application/json")], json_body)
}
