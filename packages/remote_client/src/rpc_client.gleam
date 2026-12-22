//// Client half of the `RemoteFunc` machinery – the analogue of `Invoke` in `goweb/client/invoke.go`.
////
//// JavaScript-only, so it lives in this package rather than in `remote`: `remote` must also compile to Erlang for the server.

import gleam/dynamic/decode
import gleam/fetch
import gleam/http
import gleam/http/request
import gleam/javascript/promise.{type Promise}
import gleam/json
import gleam/string
import gleam/uri
import lustre/effect.{type Effect}
import plinth/browser/location
import plinth/browser/window
import remote.{
  type RemoteFunc, type RpcError, BadStatus, DecodeError, NetworkError, Refused,
}

/// Call a remote function on the server, exactly as `Invoke` does in `goweb`. The compiler guarantees `arg` is the `RemoteFunc`'s request type and the result its response type, because both come from the same `RemoteFunc(req, res)` value.
pub fn invoke(
  func: RemoteFunc(req, res),
  arg: req,
  to_message: fn(Result(res, RpcError)) -> msg,
) -> Effect(msg) {
  use dispatch <- effect.from
  let _ =
    promise.map(send(func, arg), fn(result) { dispatch(to_message(result)) })
  Nil
}

fn send(
  func: RemoteFunc(req, res),
  arg: req,
) -> Promise(Result(res, RpcError)) {
  // Same-origin: the server that served this page also serves the endpoint, so the origin is taken from the current location.
  let origin = location.origin(window.location(window.self()))
  let assert Ok(uri) = uri.parse(origin <> "/api/" <> func.name)
  let assert Ok(base) = request.from_uri(uri)
  let req =
    base
    |> request.set_method(http.Post)
    |> request.set_header("content-type", "application/json")
    |> request.set_body(json.to_string(func.request.to_json(arg)))

  use response <- promise.await(fetch.send(req))

  case response {
    Error(error) -> promise.resolve(Error(network_error(error)))
    Ok(response) -> {
      use body <- promise.await(fetch.read_text_body(response))

      case body {
        Error(error) -> promise.resolve(Error(network_error(error)))
        Ok(body) ->
          case body.status {
            200 ->
              case json.parse(body.body, func.response.decoder) {
                Ok(res) -> promise.resolve(Ok(res))
                Error(error) ->
                  promise.resolve(Error(DecodeError(string.inspect(error))))
              }
            422 ->
              case json.parse(body.body, decode.string) {
                Ok(message) -> promise.resolve(Error(Refused(message)))
                Error(_) -> promise.resolve(Error(BadStatus(422, body.body)))
              }
            status -> promise.resolve(Error(BadStatus(status, body.body)))
          }
      }
    }
  }
}

/// The cause is written out here, because `string.inspect` gives renamed constructors in a minified build.
fn network_error(error: fetch.FetchError) -> RpcError {
  NetworkError(case error {
    fetch.NetworkError(cause) -> cause
    fetch.UnableToReadBody -> "the reply could not be read"
    fetch.InvalidJsonBody -> "the reply was not JSON"
  })
}
