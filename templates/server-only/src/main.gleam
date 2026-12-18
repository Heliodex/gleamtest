//// A server-only Gleam app: replace the echo handler with your routes and add a store package next to this one when the app needs shared types or a client.

import gleam/http/request.{type Request}
import gleam/io
import gleam/string
import mist.{type Connection}
import ssr_shell

const port = __PORT__

pub fn main() {
  io.println("Hello from __APP_NAME__!")
  ssr_shell.serve(port, handler)
}

pub fn greeting(method: String, path: String) -> String {
  method <> " " <> path <> "\n"
}

fn handler(req: Request(Connection)) {
  let method = string.uppercase(string.inspect(req.method))
  ssr_shell.string_response(200, greeting(method, req.path), [
    #("Content-Type", "text/plain; charset=utf-8"),
  ])
}
