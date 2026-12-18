//// The Gleam counterpart of the wt hello example: a server-only app that answers with the request method and path as plain text. There is no shared or client package, because there is nothing to share and no page to hydrate.

import gleam/http/request.{type Request}
import gleam/io
import gleam/list
import gleam/option
import gleam/string
import gleam/uri
import mist.{type Connection}
import ssr_shell

pub fn main() {
  io.println("Hello from hello!")
  ssr_shell.serve(4101, handler)
}

pub fn greeting(method: String, path: String) -> String {
  "hello from gleam\nmethod=" <> method <> "\npath=" <> path <> "\n"
}

pub fn spins(query: String) -> Bool {
  case uri.parse_query(query) {
    Ok(fields) -> list.any(fields, fn(field) { field == #("spin", "1") })
    Error(_) -> False
  }
}

fn hang() -> a {
  hang()
}

fn handler(req: Request(Connection)) {
  case spins(option.unwrap(req.query, "")) {
    // The spin endpoint intentionally never answers, for timeout tests.
    True -> hang()
    False -> {
      let method = string.uppercase(string.inspect(req.method))
      ssr_shell.string_response(200, greeting(method, req.path), [
        #("Content-Type", "text/plain; charset=utf-8"),
      ])
    }
  }
}
