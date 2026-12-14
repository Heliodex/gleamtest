//// Client half of the `RemoteFunc` machinery — the analogue of
//// `Invoke` in `goweb/client/invoke.go`.
////
//// JavaScript-only, so it lives here rather than in `shared`: `shared`
//// must also compile to Erlang for the server.

import gleam/fetch
import gleam/http
import gleam/http/request
import gleam/javascript/promise.{type Promise}
import gleam/json
import gleam/string
import shared.{type RemoteFunc}

pub type RpcError {
  NetworkError(String)
  BadStatus(Int, String)
  DecodeError(String)
}

/// Call a remote function on the server, exactly as `Invoke` does in
/// `goweb`. The compiler guarantees `arg` is the `RemoteFunc`'s request
/// type and the result its response type, because both come from the
/// same `RemoteFunc(req, res)` value in `shared`.
pub fn invoke(
  func: RemoteFunc(req, res),
  arg: req,
) -> Promise(Result(res, RpcError)) {
  // Same-origin in this experiment: the server listens on
  // localhost:4000 and also serves this page. Hard-coding the origin
  // mirrors the `url` constant in `goweb/client/invoke.go`.
  let req =
    request.new()
    |> request.set_method(http.Post)
    |> request.set_scheme(http.Http)
    |> request.set_host("localhost")
    |> request.set_port(4000)
    |> request.set_path("/api/" <> func.name)
    |> request.set_header("content-type", "application/json")
    |> request.set_body(json.to_string(func.request_to_json(arg)))

  use response <- promise.await(fetch.send(req))

  case response {
    Error(error) -> promise.resolve(Error(NetworkError(string.inspect(error))))
    Ok(response) -> {
      use body <- promise.await(fetch.read_text_body(response))

      case body {
        Error(error) ->
          promise.resolve(Error(NetworkError(string.inspect(error))))
        Ok(body) ->
          case body.status {
            200 ->
              case json.parse(body.body, func.response_decoder) {
                Ok(res) -> promise.resolve(Ok(res))
                Error(error) ->
                  promise.resolve(Error(DecodeError(string.inspect(error))))
              }
            status -> promise.resolve(Error(BadStatus(status, body.body)))
          }
      }
    }
  }
}
