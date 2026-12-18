//// A single-owner glite connection behind an actor process, plus the migration runner every store needs. Messages carry their own reply subject, as in the todo store: the handler replies, then returns the next state, or `None` to stop.

import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import glite.{type Connection}
import glite/config
import glite/decode as row
import glite/error as glite_error
import simplifile

/// A spawned actor handling messages of type `msg`.
pub opaque type Actor(msg) {
  Actor(subject: Subject(msg))
}

/// Spawn an actor over `initial` state. The handler runs in the actor process, replies through the subject carried by each message, and returns the next state, or `None` to stop.
pub fn spawn(
  initial: state,
  handle: fn(msg, state) -> Option(state),
) -> Actor(msg) {
  // The actor's subject must be created by the actor process itself (only the owner may receive on it), so it bootstraps itself out over a temporary subject we own.
  let bootstrap = process.new_subject()
  let _pid =
    process.spawn(fn() {
      let subject = process.new_subject()
      process.send(bootstrap, subject)
      loop(subject, initial, handle)
    })
  let assert Ok(subject) = process.receive(bootstrap, 5000)
  Actor(subject)
}

fn loop(
  subject: Subject(msg),
  state: state,
  handle: fn(msg, state) -> Option(state),
) -> Nil {
  case handle(process.receive_forever(subject), state) {
    Some(next_state) -> loop(subject, next_state, handle)
    None -> Nil
  }
}

/// Send a message that needs no reply.
pub fn send(actor: Actor(msg), message: msg) -> Nil {
  process.send(actor.subject, message)
}

/// Send a message carrying a fresh reply subject and wait for the answer. The wait exceeds the glite 10 second call timeout, so a locked database still answers with its error instead of timing out here.
pub fn call(actor: Actor(msg), make_message: fn(Subject(a)) -> msg) -> a {
  let reply_to = process.new_subject()
  process.send(actor.subject, make_message(reply_to))
  let assert Ok(value) = process.receive(reply_to, 15_000)
  value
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
