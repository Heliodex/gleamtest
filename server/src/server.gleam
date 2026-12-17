import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http.{Post}
import gleam/http/request.{type Request}
import gleam/http/response.{Response}
import gleam/io
import gleam/json
import gleam/string
import gleam/uri
import lustre/attribute
import lustre/element
import lustre/element/html
import mist.{type Connection}
import page
import rpc_server
import shared.{TodoList}
import simplifile
import todo_store.{type Store}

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

/// The page, server-rendered with Lustre: the given model is rendered into `#app` (so the page has content before — or without — any JavaScript) along with the model as JSON for the client to hydrate from, plus the module script that starts it.
fn page_shell(model: page.Model) -> String {
  let document =
    html.html([attribute.lang("en-GB")], [
      html.head([], [
        html.title([], "Gleam Tasks"),
        html.meta([
          attribute.name("viewport"),
          attribute.content("width=device-width, initial-scale=1"),
        ]),
        html.link([
          attribute.rel("stylesheet"),
          attribute.href("/styles.css"),
        ]),
        // Runs before first paint, so JavaScript browsers never flash the no-JS up/down buttons; CSS keys off this class to show the drag handle instead.
        html.script([], "document.documentElement.classList.add(\"js\")"),
        html.script(
          [attribute.type_("application/json"), attribute.id("model")],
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

/// The no-JavaScript path for all three forms: parse the posted fields, apply the matching store operation (the same one the RPC callback would), and re-render the whole page with the resulting todos. With JavaScript the submits are intercepted client-side and this handler is never hit.
fn handle_todo_form(
  req: Request(Connection),
  action: fn(List(#(String, String))) -> List(shared.Todo),
) {
  case req.method {
    Post ->
      case mist.read_body(req, 1_000_000) {
        Error(_) -> string_response(400, "Failed to read request body", [])
        Ok(req) ->
          case bit_array.to_string(req.body) {
            Error(_) ->
              string_response(400, "Request body is not valid UTF-8", [])
            Ok(body) -> {
              let fields = case uri.parse_query(body) {
                Ok(fields) -> fields
                Error(_) -> []
              }
              let model = page.model_with_todos(action(fields))

              string_response(200, page_shell(model), [
                #("Content-Type", "text/html"),
              ])
            }
          }
      }
    _ -> string_response(405, "Method not allowed", [])
  }
}

fn handle_request(store: Store, routes, req: Request(Connection)) {
  case req.path {
    "/" ->
      string_response(
        200,
        page_shell(page.model_with_todos(todo_store.list_todos(store))),
        [#("Content-Type", "text/html")],
      )

    "/todos/add" ->
      handle_todo_form(req, fn(fields) {
        todo_store.add_todo(store, page.field_string(fields, "title"))
      })

    "/todos/toggle" ->
      handle_todo_form(req, fn(fields) {
        todo_store.toggle_todo(store, page.field_int(fields, "id", -1))
      })

    "/todos/delete" ->
      handle_todo_form(req, fn(fields) {
        todo_store.delete_todo(store, page.field_int(fields, "id", -1))
      })

    "/todos/move" ->
      handle_todo_form(req, fn(fields) {
        todo_store.move_todo(
          store,
          page.field_int(fields, "id", -1),
          page.field_int(fields, "index", 0),
        )
      })

    "/styles.css" ->
      loadfile("../client/static/styles.css", [
        #("Content-Type", "text/css; charset=utf-8"),
      ])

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

  let store = todo_store.start()

  // One line per endpoint, however many there are: the route list is the whole registry, and dispatch replaces the per-endpoint nested case this used to be.
  let routes = [
    rpc_server.route(shared.list_todos_func(), fn(_req) {
      TodoList(todos: todo_store.list_todos(store))
    }),
    rpc_server.route(shared.add_todo_func(), fn(req) {
      TodoList(todos: todo_store.add_todo(store, req.title))
    }),
    rpc_server.route(shared.toggle_todo_func(), fn(req) {
      TodoList(todos: todo_store.toggle_todo(store, req.id))
    }),
    rpc_server.route(shared.move_todo_func(), fn(req) {
      TodoList(todos: todo_store.move_todo(store, req.id, req.index))
    }),
    rpc_server.route(shared.delete_todo_func(), fn(req) {
      TodoList(todos: todo_store.delete_todo(store, req.id))
    }),
  ]

  let ok =
    mist.new(fn(req) { handle_request(store, routes, req) })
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
