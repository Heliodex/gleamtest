import gleam/bit_array
import gleam/bytes_tree
import gleam/erlang/process
import gleam/http.{Post}
import gleam/http/request.{type Request}
import gleam/http/response.{Response}
import gleam/int
import gleam/io
import gleam/json
import gleam/list
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import gleam/uri
import lustre/attribute
import lustre/element
import lustre/element/html
import mist.{type Connection}
import page
import rpc_server
import shared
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

/// The page, server-rendered with Lustre: the given model is rendered into `#app` (so the page has content before – or without – any JavaScript) along with the model as JSON for the client to hydrate from, plus the module script that starts it.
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

/// The current UTC date in `YYYY-MM-DD` form, so the shared view can mark overdue tasks without either target needing a clock.
fn today_string() -> String {
  let #(date, _) =
    timestamp.system_time() |> timestamp.to_calendar(calendar.utc_offset)
  string.pad_start(int.to_string(date.year), 4, "0")
  <> "-"
  <> string.pad_start(int.to_string(calendar.month_to_int(date.month)), 2, "0")
  <> "-"
  <> string.pad_start(int.to_string(date.day), 2, "0")
}

/// Convert a store result to the message form answered over RPC and by the form handler, so a database failure is reported once, in 1 place.
fn to_result_message(
  outcome: todo_store.BoardResult,
) -> Result(shared.Board, String) {
  result.map_error(outcome, fn(message) { "database error: " <> message })
}

/// The no-JavaScript path for all forms: parse the posted fields, apply the matching store operation (the same one the RPC callback would), and re-render the whole page with the resulting board. With JavaScript the submits are intercepted client-side and this handler is never hit. A failed operation is answered with status 500.
fn handle_todo_form(
  req: Request(Connection),
  today: String,
  action: fn(List(#(String, String))) -> Result(shared.Board, String),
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
              case action(fields) {
                Ok(board) -> {
                  let model = page.model_with_board(board, today)
                  string_response(200, page_shell(model), [
                    #("Content-Type", "text/html"),
                  ])
                }
                Error(message) ->
                  string_response(500, "Failed to save: " <> message, [])
              }
            }
          }
      }
    _ -> string_response(405, "Method not allowed", [])
  }
}

fn handle_request(
  store: Store,
  today: String,
  routes,
  req: Request(Connection),
) {
  case req.path {
    "/" ->
      case todo_store.snapshot(store) {
        Ok(board) ->
          string_response(200, page_shell(page.model_with_board(board, today)), [
            #("Content-Type", "text/html"),
          ])
        Error(message) ->
          string_response(500, "Failed to load board: " <> message, [])
      }

    "/todos/add" ->
      handle_todo_form(req, today, fn(fields) {
        let request = page.add_todo_request_from_fields(fields)
        to_result_message(todo_store.add_todo(
          store,
          request.title,
          request.project_id,
          request.priority,
          request.due,
          request.notes,
        ))
      })

    "/todos/edit" ->
      handle_todo_form(req, today, fn(fields) {
        let request = page.edit_todo_request_from_fields(fields)
        to_result_message(todo_store.edit_todo(
          store,
          request.id,
          request.title,
          request.notes,
          request.priority,
          request.due,
        ))
      })

    "/todos/toggle" ->
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.toggle_todo(
          store,
          page.field_int(fields, "id", -1),
        ))
      })

    "/todos/delete" ->
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.delete_todo(
          store,
          page.field_int(fields, "id", -1),
        ))
      })

    "/todos/move" ->
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.move_todo(
          store,
          page.field_int(fields, "id", -1),
          page.field_int(fields, "index", 0),
        ))
      })

    "/projects/add" ->
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.add_project(
          store,
          page.add_project_request_from_fields(fields).name,
        ))
      })

    "/projects/delete" ->
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.delete_project(
          store,
          page.delete_project_request_from_fields(fields).id,
        ))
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
              // Requested paths with a parent-directory segment are rejected, so the build directory cannot be escaped.
              case
                list.any(string.split(req.path, "/"), fn(part) { part == ".." })
              {
                True -> string_response(404, "Not found", [])
                False ->
                  loadfile("../client/build/dev/javascript/" <> req.path, [
                    #("Content-Type", "application/javascript"),
                  ])
              }
            _ -> string_response(404, "Not found", [])
          }
      }
  }
}

pub fn main() {
  io.println("Hello from server!")

  let store = todo_store.start()
  let today = today_string()

  // One line per endpoint, however many there are: the route list is the whole registry, and dispatch replaces the per-endpoint nested case this used to be.
  let routes = [
    rpc_server.route_result(shared.list_todos_func(), fn(_req) {
      to_result_message(todo_store.snapshot(store))
    }),
    rpc_server.route_result(shared.add_todo_func(), fn(req) {
      to_result_message(todo_store.add_todo(
        store,
        req.title,
        req.project_id,
        req.priority,
        req.due,
        req.notes,
      ))
    }),
    rpc_server.route_result(shared.edit_todo_func(), fn(req) {
      to_result_message(todo_store.edit_todo(
        store,
        req.id,
        req.title,
        req.notes,
        req.priority,
        req.due,
      ))
    }),
    rpc_server.route_result(shared.toggle_todo_func(), fn(req) {
      to_result_message(todo_store.toggle_todo(store, req.id))
    }),
    rpc_server.route_result(shared.move_todo_func(), fn(req) {
      to_result_message(todo_store.move_todo(store, req.id, req.index))
    }),
    rpc_server.route_result(shared.delete_todo_func(), fn(req) {
      to_result_message(todo_store.delete_todo(store, req.id))
    }),
    rpc_server.route_result(shared.add_project_func(), fn(req) {
      to_result_message(todo_store.add_project(store, req.name))
    }),
    rpc_server.route_result(shared.delete_project_func(), fn(req) {
      to_result_message(todo_store.delete_project(store, req.id))
    }),
  ]

  let ok =
    mist.new(fn(req) { handle_request(store, today, routes, req) })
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
