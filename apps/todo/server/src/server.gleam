import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/io
import gleam/otp/static_supervisor
import gleam/result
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
  ssr_shell.handle_form_outcome_with_request(req, fn(_, fields) {
    case action(fields) {
      Ok(board) ->
        ssr_shell.Page(page_shell(page.model_with_board(board, today)))
      Error(message) ->
        ssr_shell.Failure(500, [], "Failed to save: " <> message)
    }
  })
}

fn app_routes(store: Store, today: String) -> List(ssr_shell.Route) {
  [
    ssr_shell.route("GET", "/", fn(_, _) {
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
    }),
    ssr_shell.route("POST", page.add_todo_path, fn(req, _) {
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
    }),
    ssr_shell.route("POST", page.edit_todo_path, fn(req, _) {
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
    }),
    ssr_shell.route("POST", page.toggle_todo_path, fn(req, _) {
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.toggle_todo(
          store,
          page.field_int(fields, page.id_field, -1),
        ))
      })
    }),
    ssr_shell.route("POST", page.delete_todo_path, fn(req, _) {
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.delete_todo(
          store,
          page.field_int(fields, page.id_field, -1),
        ))
      })
    }),
    ssr_shell.route("POST", page.move_todo_path, fn(req, _) {
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.move_todo(
          store,
          page.field_int(fields, page.id_field, -1),
          page.field_int(fields, page.index_field, 0),
        ))
      })
    }),
    ssr_shell.route("POST", page.add_project_path, fn(req, _) {
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.add_project(
          store,
          page.add_project_request_from_fields(fields).name,
        ))
      })
    }),
    ssr_shell.route("POST", page.delete_project_path, fn(req, _) {
      handle_todo_form(req, today, fn(fields) {
        to_result_message(todo_store.delete_project(
          store,
          page.delete_project_request_from_fields(fields).id,
        ))
      })
    }),
    ssr_shell.route("GET", "/styles.css", fn(_, _) {
      ssr_shell.load_file("../client/static/styles.css", [
        #("Content-Type", "text/css; charset=utf-8"),
      ])
    }),
  ]
}

fn handle_request(
  store: Store,
  today: String,
  rpc_routes,
  req: Request(Connection),
) {
  ssr_shell.dispatch(app_routes(store, today), req, fn(req) {
    case rpc_server.dispatch(rpc_routes, req) {
      Ok(response) -> response
      Error(Nil) ->
        ssr_shell.serve_module(req, "../client/build/dev/javascript/")
    }
  })
}

pub fn main() {
  io.println("Hello from server!")

  let store = todo_store.new()
  let today = ssr_shell.today_string()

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

  // The store and the listener share one supervision tree. The store is added first, so it starts before any request can reach it, and each restarts on its own after a crash: a store restart reopens the database under the same name, so the listener's handler keeps working. A tree that keeps crashing gives up and takes the server down rather than looping.
  let handler = fn(req) { handle_request(store, today, routes, req) }
  let assert Ok(_) =
    static_supervisor.new(strategy: static_supervisor.OneForOne)
    |> static_supervisor.add(todo_store.child(store, todo_store.default_path))
    |> static_supervisor.add(ssr_shell.listener(4000, handler))
    |> static_supervisor.start()
  process.sleep_forever()
}
