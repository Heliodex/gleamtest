import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/int
import gleam/io
import gleam/result
import gleam/string
import gleam/time/calendar
import gleam/time/timestamp
import mist.{type Connection}
import page
import rpc_server
import shared
import ssr_shell
import todo_store.{type Store}

/// The app page shell: the generic `ssr_shell` document with this app's title, stylesheet, client module, model codec, and view.
fn page_shell(model: page.Model) -> String {
  ssr_shell.page_shell(
    "Gleam Tasks",
    "/styles.css",
    "/client/client.mjs",
    page.model_to_json(model),
    page.view(model),
  )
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
  ssr_shell.handle_form(req, fn(fields) {
    case action(fields) {
      Ok(board) -> Ok(page_shell(page.model_with_board(board, today)))
      Error(message) -> Error("Failed to save: " <> message)
    }
  })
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
          ssr_shell.string_response(
            200,
            page_shell(page.model_with_board(board, today)),
            [#("Content-Type", "text/html")],
          )
        Error(message) ->
          ssr_shell.string_response(
            500,
            "Failed to load board: " <> message,
            [],
          )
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
      ssr_shell.load_file("../client/static/styles.css", [
        #("Content-Type", "text/css; charset=utf-8"),
      ])

    _ ->
      case rpc_server.dispatch(routes, req) {
        Ok(response) -> response
        Error(Nil) ->
          ssr_shell.serve_module(req, "../client/build/dev/javascript/")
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
