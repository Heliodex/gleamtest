//// Todos persisted in SQLite: a single process owns the only connection and everyone else asks it questions by message, so concurrent Mist handlers can't race each other (or the connection). Mutations write to the database file first, then reply with the whole list re-read from SQLite, so a restart loses nothing.

import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/string
import shared.{type Todo, Todo}
import simplifile
import sqlight.{type Connection}

const default_path = "data/todos.db"

pub opaque type Store {
  Store(subject: Subject(Message))
}

type Message {
  ListTodos(reply_to: Subject(List(Todo)))
  AddTodo(title: String, reply_to: Subject(List(Todo)))
  ToggleTodo(id: Int, reply_to: Subject(List(Todo)))
  DeleteTodo(id: Int, reply_to: Subject(List(Todo)))
  MoveTodo(id: Int, index: Int, reply_to: Subject(List(Todo)))
  Shutdown(reply_to: Subject(Nil))
}

type State {
  State(connection: Connection)
}

/// Start a store on the default database file, `data/todos.db` relative to
/// the server's working directory (where `dev.sh` runs it from).
pub fn start() -> Store {
  start_at(default_path)
}

/// Start a store on the SQLite file at `path`, creating it (and its parent
/// directory) if needed. `":memory:"` gives a private in-memory database,
/// which is what tests use. The connection is opened and migrated by the
/// caller — so a bad path fails loudly here, at startup — then handed to the
/// store process, which is its only user from then on.
pub fn start_at(path: String) -> Store {
  let connection = open_and_init(path)

  // The store's subject must be created by the store process itself (only
  // the owner may receive on it), so it bootstraps itself out over a
  // temporary subject we own.
  let bootstrap = process.new_subject()
  let _pid =
    process.spawn(fn() {
      let subject = process.new_subject()
      process.send(bootstrap, subject)
      loop(subject, State(connection))
    })
  let assert Ok(subject) = process.receive(bootstrap, 5000)
  Store(subject)
}

/// Close the connection and stop the store process. Mostly for tests that
/// restart a store on the same file to prove the data survived.
pub fn stop(store: Store) -> Nil {
  call(store, Shutdown)
}

fn open_and_init(path: String) -> Connection {
  let in_memory = path == ":memory:"
  case in_memory {
    False ->
      case parent_dir(path) {
        "" -> Nil
        dir -> {
          let assert Ok(_) = simplifile.create_directory_all(dir)
          Nil
        }
      }
    True -> Nil
  }

  let assert Ok(connection) = sqlight.open(path)
    as "todo_store: could not open database"
  exec(connection, "PRAGMA busy_timeout = 5000")
  case in_memory {
    // WAL is meaningless for an in-memory database.
    False -> exec(connection, "PRAGMA journal_mode = WAL")
    True -> Nil
  }
  exec(connection, "PRAGMA synchronous = FULL")
  exec(connection, "PRAGMA foreign_keys = ON")
  exec(
    connection,
    "CREATE TABLE IF NOT EXISTS todos (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       title TEXT NOT NULL,
       done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)),
       position INTEGER NOT NULL
     )",
  )

  // Seed only a brand-new database (user_version 0), not one emptied by
  // deleting every todo: those are different states and only the first
  // should get the starter tasks. user_version doubles as the schema
  // version for future migrations.
  case schema_version(connection) {
    0 -> {
      insert_seed(connection, "Write the Gleam Tasks app", True, 0)
      insert_seed(connection, "Ship it", False, 1)
      exec(connection, "PRAGMA user_version = 1")
    }
    1 -> Nil
    version ->
      panic as {
        "todo_store: unsupported schema version " <> int.to_string(version)
      }
  }

  connection
}

fn schema_version(connection: Connection) -> Int {
  let assert Ok([version]) =
    sqlight.query("PRAGMA user_version", on: connection, with: [], expecting: {
      use version <- decode.field(0, decode.int)
      decode.success(version)
    })
    as "todo_store: could not read schema version"
  version
}

fn insert_seed(
  connection: Connection,
  title: String,
  done: Bool,
  position: Int,
) -> Nil {
  run(connection, "INSERT INTO todos (title, done, position) VALUES (?, ?, ?)", [
    sqlight.text(title),
    sqlight.bool(done),
    sqlight.int(position),
  ])
}

fn parent_dir(path: String) -> String {
  let parts = string.split(path, "/")
  list.take(parts, list.length(parts) - 1) |> string.join("/")
}

fn exec(connection: Connection, sql: String) -> Nil {
  let assert Ok(_) = sqlight.exec(sql, on: connection)
    as "todo_store: statement failed"
  Nil
}

/// Run one parameterised statement that returns no rows.
fn run(
  connection: Connection,
  sql: String,
  params: List(sqlight.Value),
) -> Nil {
  let assert Ok(_) =
    sqlight.query(
      sql,
      on: connection,
      with: params,
      expecting: decode.success(Nil),
    )
    as "todo_store: statement failed"
  Nil
}

fn list_all(connection: Connection) -> List(Todo) {
  let todo_decoder = {
    use id <- decode.field(0, decode.int)
    use title <- decode.field(1, decode.string)
    use done <- decode.field(2, sqlight.decode_bool())
    decode.success(Todo(id:, title:, done:))
  }
  let assert Ok(todos) =
    sqlight.query(
      "SELECT id, title, done FROM todos ORDER BY position, id",
      on: connection,
      with: [],
      expecting: todo_decoder,
    )
    as "todo_store: could not list todos"
  todos
}

fn loop(subject: Subject(Message), state: State) -> Nil {
  let connection = state.connection
  case process.receive_forever(subject) {
    ListTodos(reply_to) -> {
      process.send(reply_to, list_all(connection))
      loop(subject, state)
    }

    AddTodo(title, reply_to) ->
      case string.trim(title) {
        "" -> {
          process.send(reply_to, list_all(connection))
          loop(subject, state)
        }
        trimmed -> {
          run(
            connection,
            "INSERT INTO todos (title, done, position)
             SELECT ?, ?, COALESCE((SELECT MAX(position) FROM todos), -1) + 1",
            [sqlight.text(trimmed), sqlight.bool(False)],
          )
          process.send(reply_to, list_all(connection))
          loop(subject, state)
        }
      }

    ToggleTodo(id, reply_to) -> {
      run(connection, "UPDATE todos SET done = 1 - done WHERE id = ?", [
        sqlight.int(id),
      ])
      process.send(reply_to, list_all(connection))
      loop(subject, state)
    }

    DeleteTodo(id, reply_to) -> {
      run(connection, "DELETE FROM todos WHERE id = ?", [sqlight.int(id)])
      process.send(reply_to, list_all(connection))
      loop(subject, state)
    }

    MoveTodo(id, index, reply_to) -> {
      // Reuse the pure, shared reorder, then renumber positions to match
      // it — all in one transaction so an interruption can't leave the
      // stored order half-moved.
      let reordered = shared.move_todo(list_all(connection), id, index)
      exec(connection, "BEGIN IMMEDIATE")
      let _ =
        list.index_map(reordered, fn(task, position) {
          run(connection, "UPDATE todos SET position = ? WHERE id = ?", [
            sqlight.int(position),
            sqlight.int(task.id),
          ])
        })
      exec(connection, "COMMIT")
      process.send(reply_to, list_all(connection))
      loop(subject, state)
    }

    Shutdown(reply_to) -> {
      let _ = sqlight.close(connection)
      process.send(reply_to, Nil)
      Nil
    }
  }
}

fn call(store: Store, make_message: fn(Subject(a)) -> Message) -> a {
  let reply_to = process.new_subject()
  process.send(store.subject, make_message(reply_to))
  let assert Ok(value) = process.receive(reply_to, 5000)
  value
}

pub fn list_todos(store: Store) -> List(Todo) {
  call(store, ListTodos)
}

pub fn add_todo(store: Store, title: String) -> List(Todo) {
  call(store, fn(reply_to) { AddTodo(title:, reply_to:) })
}

pub fn toggle_todo(store: Store, id: Int) -> List(Todo) {
  call(store, fn(reply_to) { ToggleTodo(id:, reply_to:) })
}

pub fn move_todo(store: Store, id: Int, index: Int) -> List(Todo) {
  call(store, fn(reply_to) { MoveTodo(id:, index:, reply_to:) })
}

pub fn delete_todo(store: Store, id: Int) -> List(Todo) {
  call(store, fn(reply_to) { DeleteTodo(id:, reply_to:) })
}
