//// Server half of the `RemoteFunc` machinery — the analogue of `HandleRemoteFunc` in `goweb/server/endpoints.go`.
////
//// Erlang-only, so it lives here rather than in `shared`: `shared` must also compile to JavaScript for the client.

import gleam/bit_array
import gleam/bytes_tree
import gleam/http/request.{type Request}
import gleam/http/response.{type Response, Response as HttpResponse}
import gleam/json
import gleam/list
import mist.{type Connection, type ResponseData}
import shared.{type RemoteFunc}

fn json_response(status: Int, body: String) -> Response(ResponseData) {
  HttpResponse(
    status: status,
    body: mist.Bytes(bytes_tree.from_string(body)),
    headers: [#("Content-Type", "application/json")],
  )
}

/// Serve one `RemoteFunc`: decode the request with the decoder bundled in `shared`, run `callback`, encode the reply with its encoder. Because `func` is a single `RemoteFunc(req, res)` value, the types the callback receives and returns are the very types the client sends and expects — a mismatch is a compile error, not a runtime decoding surprise.
pub fn handle_remote_func(
  req: Request(Connection),
  func: RemoteFunc(req, res),
  callback: fn(req) -> res,
) -> Response(ResponseData) {
  case mist.read_body(req, 1_000_000) {
    Error(_) -> json_response(400, "\"Failed to read request body\"")
    Ok(req) ->
      case bit_array.to_string(req.body) {
        Error(_) -> json_response(400, "\"Request body is not valid UTF-8\"")
        Ok(body) ->
          case json.parse(body, func.request_decoder) {
            // Validation happens here: a malformed payload never reaches the callback.
            Error(_) -> json_response(400, "\"Failed to decode request\"")
            Ok(in) -> {
              let out = callback(in)
              json_response(200, json.to_string(func.response_to_json(out)))
            }
          }
      }
  }
}

/// One registered endpoint: its path plus a handler with the request/response types already erased into a closure. This is what lets endpoints with different `RemoteFunc` type parameters sit in a single list.
pub opaque type Route {
  Route(
    path: String,
    handler: fn(Request(Connection)) -> Response(ResponseData),
  )
}

/// Register an endpoint for `dispatch`. The path is derived from the descriptor's name, so it cannot drift from what the client calls.
pub fn route(func: RemoteFunc(req, res), callback: fn(req) -> res) -> Route {
  Route(path: "/api/" <> func.name, handler: fn(req) {
    handle_remote_func(req, func, callback)
  })
}

/// Find the route for a request path and run its handler, or `Error(Nil)` if no route matches (the caller then falls through to static files, say).
pub fn dispatch(
  routes: List(Route),
  req: Request(Connection),
) -> Result(Response(ResponseData), Nil) {
  case list.find(routes, fn(route) { route.path == req.path }) {
    Ok(route) -> Ok(route.handler(req))
    Error(_) -> Error(Nil)
  }
}
