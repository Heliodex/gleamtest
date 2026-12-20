//// A single-owner glite connection behind a supervised actor process, plus the migration runner every store needs. Messages carry their own reply subject, as in the todo store: the handler replies, then returns the next state, or `None` to stop. Stopping normally stays stopped, while a crash (a panic or failed assert inside the handler) restarts the actor and reopens the connection, so a store recovers instead of timing its callers out forever. A supervisor shutdown runs the close function before the process exits, so the connection is never left open.

import gleam/erlang/process.{type Name, type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/otp/supervision
import gleam/result
import gleam/string
import glite.{type Connection}
import glite/config
import glite/decode as row
import glite/error as glite_error
import simplifile

/// What an actor's mailbox carries: a message from a caller, or the exit signal its supervisor sends when the tree shuts down.
type Envelope(msg) {
  Message(msg)
  Stopping
}

/// An actor handling messages of type `msg`, addressed by a registered name so that a restarted process is found under the same name.
pub opaque type Actor(msg) {
  Actor(name: Name(Envelope(msg)))
}

/// Allocate the name of an actor that is not running yet, so handlers can hold it before the supervision tree starts it.
pub fn new() -> Actor(msg) {
  Actor(process.new_name("sqlite_actor"))
}

/// The child specification that runs `target` under a supervision tree. `open` runs in the actor process at every start, so a restart reopens the database instead of reusing the old handle. `handle` replies through the subject carried by each message, then returns the next state, or `None` to stop for good. `close` runs when the supervisor shuts the actor down. A crash restarts the actor (Transient), while a normal stop stays stopped.
pub fn supervised(
  target: Actor(msg),
  open: fn() -> state,
  handle: fn(msg, state) -> Option(state),
  close: fn(state) -> Nil,
) -> supervision.ChildSpecification(Nil) {
  supervision.worker(fn() {
    actor.new_with_initialiser(5000, fn(subject) {
      // Trapping exits turns the supervisor's shutdown signal into a message, so the connection is closed rather than abandoned.
      process.trap_exits(True)
      let selector =
        process.new_selector()
        |> process.select(subject)
        |> process.select_trapped_exits(fn(_exit) { Stopping })
      Ok(actor.initialised(open()) |> actor.selecting(selector))
    })
    |> actor.named(target.name)
    |> actor.on_message(fn(state, envelope) {
      case envelope {
        Message(message) ->
          case handle(message, state) {
            Some(next) -> actor.continue(next)
            None -> actor.stop()
          }
        Stopping -> {
          close(state)
          actor.stop()
        }
      }
    })
    |> actor.start()
  })
  |> supervision.restart(supervision.Transient)
}

/// Send a message that needs no reply.
pub fn send(target: Actor(msg), message: msg) -> Nil {
  process.send(process.named_subject(target.name), Message(message))
}

/// Send a message carrying a fresh reply subject and wait for the answer. The wait exceeds the glite 10 second call timeout, so a locked database still answers with its error instead of timing out here.
pub fn call(target: Actor(msg), make_message: fn(Subject(a)) -> msg) -> a {
  process.call(process.named_subject(target.name), 15_000, fn(reply_to) {
    Message(make_message(reply_to))
  })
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
