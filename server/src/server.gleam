import gleam/bytes_tree
import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/http/response.{Response}
import gleam/int
import gleam/io
import gleam/json
import gleam/string
import lustre/attribute
import lustre/element
import lustre/element/html
import mist.{type Connection}
import page
import rpc_server
import shared.{type Greeting, type Person, type Thing, Greeting, Thing}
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

fn greet_callback(person: Person) -> Greeting {
  Greeting(
    message: "Hello, "
    <> person.name
    <> "! You are "
    <> int.to_string(person.age)
    <> " years old.",
  )
}

/// The page, server-rendered with Lustre: the initial view is rendered into `#app` (so the page has content before any JavaScript runs) along with the initial model as JSON for the client to hydrate from, plus the module script that starts it.
fn page_shell() -> String {
  let model = page.initial_model()

  let document =
    html.html([attribute.lang("en-GB")], [
      html.head([], [
        html.title([], "Gleam test"),
        html.style([], "body { background: black; color: white; }"),
        html.script(
          [
            attribute.type_("application/json"),
            attribute.id("model"),
          ],
          json.to_string(page.model_to_json(model)),
        ),
        html.script(
          [attribute.type_("module")],
          "import { main } from \"/client/client.mjs\"\n\nmain()",
        ),
      ]),
      html.body([], [html.div([attribute.id("app")], [page.view(model)])]),
    ])

  element.to_document_string(document)
}

fn handle_request(routes, req: Request(Connection)) {
  case req.path {
    "/" -> string_response(200, page_shell(), [#("Content-Type", "text/html")])

    _ ->
      case rpc_server.dispatch(routes, req) {
        Ok(response) -> response
        Error(Nil) ->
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

  // One line per endpoint, however many there are: the route list is the whole registry, and dispatch replaces the per-endpoint nested case this used to be.
  let routes = [
    rpc_server.route(shared.thing_func(), thing_callback),
    rpc_server.route(shared.greet_func(), greet_callback),
  ]

  let ok =
    mist.new(fn(req) { handle_request(routes, req) })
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
