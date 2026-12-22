import envoy
import formal/form.{type Schema}
import forms
import gleam/erlang/process.{type Pid, type Subject}
import gleam/http/request.{type Request}
import gleam/http/response
import gleam/io
import gleam/json
import gleam/option.{type Option}
import gleam/otp/actor
import gleam/otp/static_supervisor
import gleam/result
import gleam/string_tree
import mist.{type Connection}
import page
import rpc_server
import shared
import ssr_shell
import todo_store.{type Store}

/// The minified client that `prod.sh` builds.
const bundle_path = "/client.js"

/// The script that the page loads: the bundle when `CLIENT_BUNDLE` is `1`, and otherwise the unbundled modules that `dev.sh` rebuilds.
fn client_module() -> String {
  case envoy.get("CLIENT_BUNDLE") {
    Ok("1") -> bundle_path
    _ -> "/client/client.mjs"
  }
}

/// The app page shell: the generic `ssr_shell` document with this app's title, stylesheet, client module, model codec, and view.
fn page_shell(model: page.Model) -> String {
  ssr_shell.page_shell(
    "Gleam Tasks",
    "/styles.css",
    client_module(),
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

/// Why a form submission was not saved: the shared rules refused its fields, or the store failed.
type FormFailure {
  Rejected(List(#(String, String)))
  StoreFailed(String)
}

/// Convert a store result to a form result, so a database failure is reported as a `StoreFailed`.
fn form_store(
  outcome: todo_store.BoardResult,
) -> Result(shared.Board, FormFailure) {
  result.map_error(to_result_message(outcome), StoreFailed)
}

/// The no-JavaScript path for all forms: parse the posted fields, apply the same shared rules and store operation the RPC callback uses, and re-render the whole page with the resulting board. With JavaScript the submits are intercepted client-side and this handler is never hit. A refused submission is answered with status 422 and the page again, showing each refusal message by its input, with what was typed, so the person sees why nothing changed. A failed store operation is answered with status 500.
fn handle_todo_form(
  store: Store,
  req: Request(body),
  fields: List(#(String, String)),
  today: String,
  form: Option(page.FormId),
  action: fn(List(#(String, String))) -> Result(shared.Board, FormFailure),
) {
  ssr_shell.form_response(req, fields, fn(_, fields) {
    case action(fields) {
      Ok(board) ->
        ssr_shell.Page(page_shell(page.model_with_board(board, today)))
      Error(Rejected(errors)) ->
        case todo_store.snapshot(store) {
          Ok(board) ->
            ssr_shell.Failure(422, [#("Content-Type", "text/html")], {
              let model = page.model_with_board(board, today)
              page_shell(page.refuse(model, form, fields, errors))
            })
          Error(snapshot_error) ->
            ssr_shell.Failure(500, [], "Failed to save: " <> snapshot_error)
        }
      Error(StoreFailed(message)) ->
        ssr_shell.Failure(500, [], "Failed to save: " <> message)
    }
  })
}

/// A form route, which reads its fields with the schema that the client also runs, then saves the request.
fn post(
  store: Store,
  today: String,
  path: String,
  form: fn(List(#(String, String))) -> Option(page.FormId),
  schema: Schema(request),
  save: fn(request) -> todo_store.BoardResult,
) -> ssr_shell.Route(body) {
  ssr_shell.form_route("POST", path, fn(req, _, fields) {
    handle_todo_form(store, req, fields, today, form(fields), fn(fields) {
      use request <- result.try(result.map_error(
        forms.read(schema, fields),
        Rejected,
      ))
      form_store(save(request))
    })
  })
}

/// The form of a route whose inputs are all hidden.
fn no_form(_fields: List(#(String, String))) -> Option(page.FormId) {
  option.None
}

fn app_routes(store: Store, today: String) -> List(ssr_shell.Route(body)) {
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
    post(
      store,
      today,
      page.add_todo_path,
      fn(_) { option.Some(page.AddTaskForm) },
      forms.add_todo(),
      fn(request) {
        todo_store.add_todo(
          store,
          request.title,
          request.project_id,
          request.priority,
          request.due,
          request.notes,
        )
      },
    ),
    post(
      store,
      today,
      page.edit_todo_path,
      page.edit_form_id,
      forms.edit_todo(),
      fn(request) {
        todo_store.edit_todo(
          store,
          request.id,
          request.title,
          request.notes,
          request.priority,
          request.due,
        )
      },
    ),
    post(
      store,
      today,
      page.toggle_todo_path,
      no_form,
      forms.toggle_todo(),
      fn(request) { todo_store.toggle_todo(store, request.id) },
    ),
    post(
      store,
      today,
      page.delete_todo_path,
      no_form,
      forms.delete_todo(),
      fn(request) { todo_store.delete_todo(store, request.id) },
    ),
    post(
      store,
      today,
      page.move_todo_path,
      no_form,
      forms.move_todo(),
      fn(request) { todo_store.move_todo(store, request.id, request.index) },
    ),
    post(
      store,
      today,
      page.add_project_path,
      fn(_) { option.Some(page.AddProjectForm) },
      forms.add_project(),
      fn(request) { todo_store.add_project(store, request.name) },
    ),
    post(
      store,
      today,
      page.delete_project_path,
      no_form,
      forms.delete_project(),
      fn(request) { todo_store.delete_project(store, request.id) },
    ),
    ssr_shell.route("GET", bundle_path, fn(_, _) {
      ssr_shell.load_file("../client/dist/client.js", [
        #("Content-Type", "application/javascript"),
      ])
    }),
    ssr_shell.route("GET", "/styles.css", fn(_, _) {
      ssr_shell.load_file("../client/static/styles.css", [
        #("Content-Type", "text/css; charset=utf-8"),
      ])
    }),
  ]
}

/// How often an idle event stream is written to, which finds closed connections and restarted stores.
const heartbeat_ms = 15_000

type StreamMessage {
  Changed(shared.Board)
  Heartbeat
}

type Stream {
  Stream(subject: Subject(StreamMessage), store_pid: Pid)
}

/// Push the board to 1 browser as server-sent events, encoded as the RPC replies are. The stream is ended if the store restarts, so that the browser reconnects and subscribes again.
fn events(store: Store, req: Request(Connection)) {
  mist.server_sent_events(
    request: req,
    initial_response: response.new(200),
    init: fn(subject) {
      let store_pid =
        todo_store.subscribe(store, fn(board) {
          process.send(subject, Changed(board))
        })
      process.send_after(subject, heartbeat_ms, Heartbeat)
      Stream(subject:, store_pid:)
    },
    loop: fn(stream: Stream, message, connection) {
      let #(event, alive) = case message {
        Changed(board) -> #(
          mist.event(
            string_tree.from_string(
              json.to_string(shared.board_codec().to_json(board)),
            ),
          ),
          True,
        )
        // Browsers ignore a named event that nothing listens for.
        Heartbeat -> {
          process.send_after(stream.subject, heartbeat_ms, Heartbeat)
          #(
            mist.event(string_tree.new()) |> mist.event_name("heartbeat"),
            process.is_alive(stream.store_pid),
          )
        }
      }
      case alive, mist.send_event(connection, event) {
        True, Ok(_) -> actor.continue(stream)
        _, _ -> actor.stop()
      }
    },
  )
}

fn handle_request(store: Store, rpc_routes, req: Request(Connection)) {
  // The stream needs the socket itself, so it is not one of the app routes.
  case req.path == page.events_path {
    True -> events(store, req)
    False ->
      ssr_shell.dispatch(app_routes(store, shared.today()), req, fn(req) {
        case rpc_server.dispatch(rpc_routes, req) {
          Ok(response) -> response
          Error(Nil) ->
            ssr_shell.serve_module(req, "../client/build/dev/javascript/")
        }
      })
  }
}

/// The app's HTTP-level core, which the socket also goes through: the same page, fragment, and form routes, given a request and the fields its form body carried. Tests call this to exercise method and path to response, with no socket or RPC body.
pub fn respond(
  store: Store,
  today: String,
  req: Request(body),
  fields: List(#(String, String)),
) {
  ssr_shell.respond(app_routes(store, today), req, fields, fn(_) {
    ssr_shell.string_response(404, "Not found", [])
  })
}

pub fn main() {
  io.println("Hello from server!")

  let store = todo_store.new()

  // One line per endpoint, however many there are: the route list is the whole registry, and dispatch replaces the per-endpoint nested case this used to be.
  let routes = [
    rpc_server.route_result(shared.list_todos_func(), fn(_req) {
      to_result_message(todo_store.snapshot(store))
    }),
    rpc_server.route_checked(
      shared.add_todo_func(),
      shared.validate_add_todo,
      fn(valid) {
        to_result_message(todo_store.add_todo(
          store,
          valid.title,
          valid.project_id,
          valid.priority,
          valid.due,
          valid.notes,
        ))
      },
    ),
    rpc_server.route_checked(
      shared.edit_todo_func(),
      shared.validate_edit_todo,
      fn(valid) {
        to_result_message(todo_store.edit_todo(
          store,
          valid.id,
          valid.title,
          valid.notes,
          valid.priority,
          valid.due,
        ))
      },
    ),
    rpc_server.route_result(shared.toggle_todo_func(), fn(req) {
      to_result_message(todo_store.toggle_todo(store, req.id))
    }),
    rpc_server.route_result(shared.move_todo_func(), fn(req) {
      to_result_message(todo_store.move_todo(store, req.id, req.index))
    }),
    rpc_server.route_result(shared.delete_todo_func(), fn(req) {
      to_result_message(todo_store.delete_todo(store, req.id))
    }),
    rpc_server.route_checked(
      shared.add_project_func(),
      shared.validate_add_project,
      fn(valid) { to_result_message(todo_store.add_project(store, valid.name)) },
    ),
    rpc_server.route_result(shared.delete_project_func(), fn(req) {
      to_result_message(todo_store.delete_project(store, req.id))
    }),
  ]

  // The store and the listener share one supervision tree. The store is added first, so it starts before any request can reach it, and each restarts on its own after a crash: a store restart reopens the database under the same name, so the listener's handler keeps working. A tree that keeps crashing gives up and takes the server down rather than looping.
  let handler = fn(req) { handle_request(store, routes, req) }
  ssr_shell.run(
    static_supervisor.new(strategy: static_supervisor.OneForOne)
    |> static_supervisor.add(todo_store.child(store, todo_store.default_path))
    |> static_supervisor.add(ssr_shell.listener(4000, handler)),
  )
}
