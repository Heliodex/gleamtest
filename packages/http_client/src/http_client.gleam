//// A minimal HTTP client for Erlang servers, over OTP `httpc`. `gleam_fetch` is JavaScript-only, so Gleam servers had no way to call out over HTTP; this package fills that gap for server-to-server calls such as webhooks and loopback job delivery.

import gleam/string

/// A completed HTTP response: a status code and the body as text.
pub type Response {
  Response(status: Int, body: String)
}

@external(erlang, "http_client_ffi", "request")
fn request_(
  method: String,
  url: String,
  headers: List(#(String, String)),
  body: String,
) -> Result(Response, String)

/// Make an HTTP request with a text body. The method is case-insensitive, and a 5 second connect timeout and 10 second overall timeout apply.
pub fn request(
  method: String,
  url: String,
  headers: List(#(String, String)),
  body: String,
) -> Result(Response, String) {
  request_(string.lowercase(method), url, headers, body)
}

/// Make a GET request with no body.
pub fn get(url: String) -> Result(Response, String) {
  request("GET", url, [], "")
}

/// Make a POST request with a JSON body.
pub fn post_json(url: String, json_body: String) -> Result(Response, String) {
  request("POST", url, [#("Content-Type", "application/json")], json_body)
}
