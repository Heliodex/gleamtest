//// A single-owner glite connection behind a supervised actor process, plus the migration runner every store needs. Messages carry their own reply subject, as in the todo store: the handler replies, then returns the next state, or `None` to stop. Stopping normally stays stopped, while a crash (a panic or failed assert inside the handler) restarts the actor with the initial state, so a store recovers with the same connection instead of timing its callers out forever.

import gleam/erlang/process.{type Name, type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/static_supervisor as supervisor
import gleam/otp/supervision
import gleam/result
import gleam/string
import glite.{type Connection}
import glite/config
import glite/decode as row
import glite/error as glite_error
import simplifile

/// A supervised actor handling messages of type `msg`, addressed by its registered name so a restarted process is found under the same name.
pub opaque type Actor(msg) {
  Actor(name: Name(msg))
}

/// Spawn an actor over `initial` state under its own supervisor. The handler runs in the actor process, replies through the subject carried by each message, and returns the next state, or `None` to stop for good. A crash restarts the actor from `initial` (Transient), which is safe here because the state a store holds is its connection, and glite connections may be shared between processes freely.
pub fn spawn(
  initial: state,
  handle: fn(msg, state) -> Option(state),
) -> Actor(msg) {
  let name = process.new_name("sqlite_actor")
  let child =
    supervision.worker(fn() {
      actor.new(initial)
      |> actor.named(name)
      |> actor.on_message(fn(state, message) {
        case handle(message, state) {
          Some(next) -> actor.continue(next)
          None -> actor.stop()
        }
      })
      |> actor.start()
    })
    |> supervision.restart(supervision.Transient)
  let assert Ok(_) =
    supervisor.new(strategy: supervisor.OneForOne)
    |> supervisor.add(child)
    |> supervisor.start()
  Actor(name:)
}

/// Send a message that needs no reply.
pub fn send(actor: Actor(msg), message: msg) -> Nil {
  process.send(process.named_subject(actor.name), message)
}

/// Send a message carrying a fresh reply subject and wait for the answer. The wait exceeds the glite 10 second call timeout, so a locked database still answers with its error instead of timing out here.
pub fn call(actor: Actor(msg), make_message: fn(Subject(a)) -> msg) -> a {
  process.call(process.named_subject(actor.name), 15_000, make_message)
}

fn describe(error: glite_error.Error) -> String {
  glite_error.describe(error)
}

/// Open a database file, creating its parent directory if needed. WAL mode, full sync, and foreign keys are on, by glite config defaults.
pub fn connect_file(path: String) -> Result(Connection, String) {
  case parent_dir(path) {
    "" -> Nil
    dir ->
      case simplifile.create_directory_all(dir) {
        Ok(_) -> Nil
        Error(_) -> Nil
      }
  }
  result.map_error(glite.connect(config.new(path)), describe)
}

/// Open a private in-memory database.
pub fn connect_memory() -> Result(Connection, String) {
  result.map_error(glite.connect(config.memory()), describe)
}

fn parent_dir(path: String) -> String {
  let parts = string.split(path, "/")
  list.take(parts, list.length(parts) - 1) |> string.join("/")
}

/// Apply schema steps `(version, sql)` in order to every version above the stored `user_version`, returning the previous version. A stored version newer than every step is an error rather than a guess.
pub fn migrate(
  connection: Connection,
  steps: List(#(Int, String)),
) -> Result(Int, String) {
  use current <- result.try(result.map_error(
    glite.user_version(connection),
    describe,
  ))
  let newest = list.fold(steps, current, fn(acc, step) { int.max(acc, step.0) })
  case current > newest {
    True -> Error("unsupported schema version " <> int.to_string(current))
    False -> {
      let pending = list.filter(steps, fn(step) { step.0 > current })
      use _ <- result.try(
        list.fold(pending, Ok(Nil), fn(acc, step) {
          result.try(acc, fn(_) { apply_step(connection, step) })
        }),
      )
      Ok(current)
    }
  }
}

fn apply_step(
  connection: Connection,
  step: #(Int, String),
) -> Result(Nil, String) {
  let #(version, sql) = step
  use _ <- result.try(result.map_error(
    glite.exec_script(connection, sql),
    describe,
  ))
  result.map_error(glite.set_user_version(connection, version), describe)
}

/// Run one parameterised statement, returning the rows changed.
pub fn exec(
  connection: Connection,
  sql: String,
  params: List(glite.Param),
) -> Result(Int, String) {
  result.map_error(glite.exec(connection, sql, params), describe)
}

/// Run a query and decode every row.
pub fn query(
  connection: Connection,
  sql: String,
  params: List(glite.Param),
  decoder: row.RowDecoder(a),
) -> Result(List(a), String) {
  result.map_error(glite.query(connection, sql, params, decoder), describe)
}

/// Run a query returning exactly 1 integer.
pub fn query_one_int(
  connection: Connection,
  sql: String,
  params: List(glite.Param),
) -> Result(Int, String) {
  result.map_error(
    glite.query_one(connection, sql, params, row.single(row.int)),
    describe,
  )
}
