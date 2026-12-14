import gleam/bytes_tree
import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/http/response.{Response}
import gleam/io
import gleam/string
import mist.{type Connection}
import rpc_server
import shared.{type Thing, Thing}
import simplifile

fn string_response(status, body, headers) {
  Response(
    status: status,
    body: mist.Bytes(bytes_tree.from_string(body)),
    headers: headers,
  )
}

fn loadfile(filename, headers) {
  let file = simplifile.read(filename)

  case file {
    Ok(content) -> string_response(200, content, headers)
    Error(_) ->
      string_response(404, "File " <> filename <> " not found", headers)
  }
}

fn thing_callback(thing: Thing) -> Thing {
  io.println("sending...")
  process.sleep(500)
  // Simulate processing time, as in goweb
  io.println("sent")
  Thing(a: thing.a <> " processed", b: thing.b + 1)
}

fn handle_request(req: Request(Connection)) {
  case req.path {
    "/" ->
      loadfile("../main.html", [
        #("Content-Type", "text/html"),
      ])

    _ ->
      case req.path == "/api/" <> shared.thing_func().name {
        True ->
          rpc_server.handle_remote_func(
            req,
            shared.thing_func(),
            thing_callback,
          )
        False ->
          case string.ends_with(req.path, ".mjs") {
            True ->
              // TODO: possible security issue if the path contains loads of ../s
              loadfile("../client/build/dev/javascript/" <> req.path, [
                #("Content-Type", "application/javascript"),
              ])
            _ -> string_response(404, "Not found", [])
          }
      }
  }
}

pub fn main() {
  io.println("Hello from server!")

  let ok =
    mist.new(handle_request)
    |> mist.bind("localhost")
    |> mist.with_ipv6
    |> mist.port(4000)
    |> mist.start

  case ok {
    Error(_) -> io.println("Failed to start server")
    _ -> Nil
  }

  process.sleep_forever()
}
