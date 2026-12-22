//// Todos persisted in SQLite: a single process owns the only connection and everyone else asks it questions by message, so concurrent Mist handlers cannot race each other (or the connection). Mutations write to the database file first, then reply with the whole board re-read from SQLite, so a restart loses nothing.
//// Runtime SQL failures are returned as errors to the caller, rather than crashing the store process. Startup failures still fail loudly, because a server with no usable database cannot serve anything.
//// The glite driver reports a locked database as a typed Busy error, unlike the previous sqlight/esqlite driver, whose busy step crashed the calling process. The actor is retained because it serialises board reads and mutations in 1 place.

import gleam/erlang/process.{type Pid, type Subject}
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/otp/static_supervisor as supervisor
import gleam/otp/supervision
import gleam/result
import gleam/string
import glite.{type Connection, Database, RolledBack}
import glite/decode as row
import glite/error as glite_error
import glite/tx
import shared.{
  type Board, type Priority, type Project, type Todo, Board, Project, Todo,
}
import sqlite_actor
import ssr_shell

/// The database file that the server uses, relative to the server's working directory (where `dev.sh` runs it from).
pub const default_path = "data/todos.db"

pub opaque type Store {
  Store(actor: sqlite_actor.Actor(Message))
}

/// A board snapshot, or a description of the database error that prevented it. Every store operation returns this form.
pub type BoardResult =
  Result(Board, String)

type Message {
  ListBoard(reply_to: Subject(BoardResult))
  AddProject(name: String, reply_to: Subject(BoardResult))
  DeleteProject(id: Int, reply_to: Subject(BoardResult))
  AddTodo(
    title: String,
    project_id: Int,
    priority: Priority,
    due: Option(String),
    notes: String,
    reply_to: Subject(BoardResult),
  )
  EditTodo(
    id: Int,
    title: String,
    notes: String,
    priority: Priority,
    due: Option(String),
    reply_to: Subject(BoardResult),
  )
  ToggleTodo(id: Int, reply_to: Subject(BoardResult))
  DeleteTodo(id: Int, reply_to: Subject(BoardResult))
  MoveTodo(id: Int, index: Int, reply_to: Subject(BoardResult))
  Subscribe(subscriber: Subscriber, reply_to: Subject(Pid))
  Shutdown(reply_to: Subject(Nil))
}

/// A process that is told about every change, and how to tell it.
type Subscriber {
  Subscriber(owner: Pid, notify: fn(Board) -> Nil)
}

type State {
  State(connection: Connection, revision: Int, subscribers: List(Subscriber))
}

/// Allocate a store that is not running yet, so the server can hold its handle before the supervision tree starts it with `child`.
pub fn new() -> Store {
  Store(sqlite_actor.new())
}

/// The child specification that runs `store` on the SQLite file at `path` under a supervision tree. The file is opened and migrated each time the store starts, so a crash restarts the store with a fresh connection to the same data. A failure to open fails the tree's start, which keeps a bad path loud at startup.
pub fn child(
  store: Store,
  path: String,
) -> supervision.ChildSpecification(Nil) {
  sqlite_actor.supervised(
    store.actor,
    // The revision starts from the clock, so that it keeps rising across restarts.
    fn() {
      State(open_and_init(path), ssr_shell.unix_seconds() * 1_000_000, [])
    },
    handle_message,
    fn(state) {
      let _ = glite.disconnect(state.connection)
      io.println("todo_store: connection closed")
      Nil
    },
  )
}

/// Start a store on the SQLite file at `path`, creating it (and its parent directory) if needed, under a supervisor of its own. `":memory:"` gives a private in-memory database, which is what tests use. Used where the store is not part of a larger tree, such as tests.
pub fn start_at(path: String) -> Store {
  let store = new()
  let assert Ok(_) =
    supervisor.new(strategy: supervisor.OneForOne)
    |> supervisor.add(child(store, path))
    |> supervisor.start()
  store
}

/// Close the connection and stop the store process for good. Mostly for tests that restart a store on the same file to prove the data survived.
pub fn stop(store: Store) -> Nil {
  call(store, Shutdown)
}

fn call(store: Store, make_message: fn(Subject(a)) -> Message) -> a {
  sqlite_actor.call(store.actor, make_message)
}

fn db_error(error: glite_error.Error) -> String {
  glite_error.describe(error)
}

fn open_and_init(path: String) -> Connection {
  let opened = case path == ":memory:" {
    True -> sqlite_actor.connect_memory()
    False -> sqlite_actor.connect_file(path)
  }
  let assert Ok(connection) = opened as "todo_store: could not open database"

  // Migration steps are cumulative: step 1 creates the version 1 schema, and step 2 rebuilds the todos table into the version 2 shape. A fresh database therefore passes through version 1 internally. Seeding happens only when the previous version was 0, not for 1 emptied by deleting every todo: those are different states and only the first should get the starter tasks.
  let assert Ok(previous) = sqlite_actor.migrate(connection, migration_steps())
    as "todo_store: migration failed"
  case previous {
    // The Inbox project already exists here, because a fresh database passed through the version 2 migration step, which inserts it.
    0 -> {
      seed(
        connection,
        "Write the Gleam Tasks app",
        "Projects, priorities, due dates and notes now survive restarts in SQLite.",
        True,
        shared.Medium,
        None,
        0,
      )
      seed(connection, "Ship it", "", False, shared.High, None, 1)
      Nil
    }
    _ -> Nil
  }

  connection
}

fn migration_steps() -> List(#(Int, String)) {
  [
    #(1, v1_schema_sql()),
    #(2, v2_migration_sql()),
  ]
}

fn v1_schema_sql() -> String {
  "CREATE TABLE IF NOT EXISTS todos (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     title TEXT NOT NULL,
     done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)),
     position INTEGER NOT NULL
   );"
}

/// Rebuild the version 1 todos table into version 2 in 1 transaction: existing tasks keep their ids, order, and completion state, and land in a new Inbox project with neutral defaults for the new fields. The table is rebuilt rather than altered, because SQLite refuses to add a REFERENCES column with a non-NULL default while foreign keys are on.
fn v2_migration_sql() -> String {
  "BEGIN IMMEDIATE;
   CREATE TABLE IF NOT EXISTS projects (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     name TEXT NOT NULL
   );
   INSERT INTO projects (id, name) VALUES (1, 'Inbox');
   CREATE TABLE todos_v2 (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     title TEXT NOT NULL,
     notes TEXT NOT NULL DEFAULT '',
     done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)),
     priority INTEGER NOT NULL DEFAULT 1 CHECK (priority IN (0, 1, 2)),
     due TEXT,
     project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
     position INTEGER NOT NULL
   );
   INSERT INTO todos_v2 (id, title, notes, done, priority, due, project_id, position)
     SELECT id, title, '', done, 1, NULL, 1, position FROM todos;
   DROP TABLE todos;
   ALTER TABLE todos_v2 RENAME TO todos;
   CREATE INDEX IF NOT EXISTS todos_project_position
     ON todos (project_id, position, id);
   COMMIT;"
}

fn seed(
  connection: Connection,
  title: String,
  notes: String,
  done: Bool,
  priority: Priority,
  due: Option(String),
  position: Int,
) -> Nil {
  let assert Ok(_) =
    glite.exec(
      connection,
      "INSERT INTO todos (title, notes, done, priority, due, project_id, position)
       VALUES (?, ?, ?, ?, ?, 1, ?)",
      [
        glite.text(title),
        glite.text(notes),
        glite.bool(done),
        glite.int(shared.priority_to_int(priority)),
        glite.nullable(due, glite.text),
        glite.int(position),
      ],
    )
    as "todo_store: seed failed"
  Nil
}

/// Run one parameterised statement, reporting failure to the caller instead of crashing the store. Used at runtime.
fn try_run(
  connection: Connection,
  sql: String,
  params: List(glite.Param),
) -> Result(Nil, String) {
  case result.map_error(glite.exec(connection, sql, params), db_error) {
    Ok(_) -> Ok(Nil)
    Error(message) -> Error(message)
  }
}

fn list_projects(connection: Connection) -> Result(List(Project), String) {
  let project_decoder = {
    use id <- row.element(0, row.int)
    use name <- row.element(1, row.text)
    row.success(Project(id:, name:))
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT id, name FROM projects ORDER BY id",
      [],
      project_decoder,
    ),
    db_error,
  )
}

fn list_all(connection: Connection) -> Result(List(Todo), String) {
  let todo_decoder = {
    use id <- row.element(0, row.int)
    use title <- row.element(1, row.text)
    use notes <- row.element(2, row.text)
    // The glite bool decoder accepts the 0 and 1 integers SQLite uses for booleans.
    use done <- row.element(3, row.bool)
    use priority <- row.element(4, row.int)
    use due <- row.element(5, row.optional(row.text))
    use project_id <- row.element(6, row.int)
    row.success(Todo(
      id:,
      title:,
      notes:,
      done:,
      priority: shared.priority_from_int(priority),
      due: shared.valid_due(due),
      project_id:,
    ))
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT id, title, notes, done, priority, due, project_id
       FROM todos ORDER BY project_id, position, id",
      [],
      todo_decoder,
    ),
    db_error,
  )
}

fn board(connection: Connection) -> BoardResult {
  case list_projects(connection) {
    Error(message) -> Error(message)
    Ok(projects) ->
      result.map(list_all(connection), fn(todos) {
        Board(todos:, projects:, revision: 0)
      })
  }
}

/// Resolve the requested project, falling back to the first project when the request names a project that no longer exists, because a stale form must not crash the store with a foreign-key failure.
fn resolve_project(
  connection: Connection,
  requested: Int,
) -> Result(Int, String) {
  use projects <- result.try(list_projects(connection))
  case list.any(projects, fn(project) { project.id == requested }) {
    True -> Ok(requested)
    False -> Ok(list.first(projects) |> fn(r) { result_to_id(r) })
  }
}

fn result_to_id(result: Result(Project, Nil)) -> Int {
  case result {
    Ok(project) -> project.id
    Error(_) -> -1
  }
}

fn move_in_transaction(
  connection: Connection,
  reordered: List(Todo),
) -> BoardResult {
  let outcome =
    glite.transaction(connection, glite.Immediate, fn(tx) {
      list.index_map(reordered, fn(item, position) {
        result.map_error(
          tx.exec(tx, "UPDATE todos SET position = ? WHERE id = ?", [
            glite.int(position),
            glite.int(item.id),
          ]),
          db_error,
        )
        |> result.map(fn(_) { Nil })
      })
      |> list.fold(Ok(Nil), fn(acc, update) {
        result.try(acc, fn(_) { update })
      })
    })
  case outcome {
    Ok(_) -> board(connection)
    Error(RolledBack(message)) -> Error(message)
    Error(Database(error)) -> Error(db_error(error))
  }
}

fn stamp(result: BoardResult, revision: Int) -> BoardResult {
  result.map(result, fn(board) { Board(..board, revision:) })
}

/// Answer a mutation, and push the new board to every subscriber that is still alive.
fn publish(
  state: State,
  reply_to: Subject(BoardResult),
  outcome: BoardResult,
) -> Option(State) {
  case outcome {
    Error(message) -> {
      process.send(reply_to, Error(message))
      Some(state)
    }
    Ok(board) -> {
      let revision = state.revision + 1
      let board = Board(..board, revision:)
      let subscribers =
        list.filter(state.subscribers, fn(subscriber) {
          process.is_alive(subscriber.owner)
        })
      list.each(subscribers, fn(subscriber) { subscriber.notify(board) })
      process.send(reply_to, Ok(board))
      Some(State(..state, revision:, subscribers:))
    }
  }
}

fn handle_message(message: Message, state: State) -> Option(State) {
  let connection = state.connection
  case message {
    ListBoard(reply_to) -> {
      process.send(reply_to, stamp(board(connection), state.revision))
      Some(state)
    }

    AddProject(name, reply_to) ->
      case string.trim(name) {
        "" -> {
          process.send(reply_to, Error(shared.empty_project_name_message))
          Some(state)
        }
        trimmed -> {
          let result =
            result.try(
              try_run(connection, "INSERT INTO projects (name) VALUES (?)", [
                glite.text(trimmed),
              ]),
              fn(_) { board(connection) },
            )
          publish(state, reply_to, result)
        }
      }

    DeleteProject(id, reply_to) -> {
      // The final project is never deleted, so a board always has somewhere for new tasks to go. The cascade removes its tasks.
      let result = {
        use projects <- result.try(list_projects(connection))
        case list.length(projects) > 1 {
          True ->
            result.try(
              try_run(connection, "DELETE FROM projects WHERE id = ?", [
                glite.int(id),
              ]),
              fn(_) { board(connection) },
            )
          False -> board(connection)
        }
      }
      publish(state, reply_to, result)
    }

    AddTodo(title, project_id, priority, due, notes, reply_to) -> {
      // The store checks the same rules as the RPC and form paths, so a bad title or due date is refused here too.
      let result = {
        use #(trimmed, due) <- result.try(shared.check_todo_fields(title, due))
        use project <- result.try(resolve_project(connection, project_id))
        result.try(
          try_run(
            connection,
            "INSERT INTO todos (title, notes, done, priority, due, project_id, position)
             SELECT ?, ?, ?, ?, ?, ?,
                    COALESCE((SELECT MAX(position) FROM todos WHERE project_id = ?), -1) + 1",
            [
              glite.text(trimmed),
              glite.text(string.trim(notes)),
              glite.bool(False),
              glite.int(shared.priority_to_int(priority)),
              glite.nullable(due, glite.text),
              glite.int(project),
              glite.int(project),
            ],
          ),
          fn(_) { board(connection) },
        )
      }
      publish(state, reply_to, result)
    }

    EditTodo(id, title, notes, priority, due, reply_to) -> {
      let result = {
        use #(trimmed, due) <- result.try(shared.check_todo_fields(title, due))
        use all <- result.try(list_all(connection))
        case list.find(all, fn(task) { task.id == id }) {
          Error(_) -> board(connection)
          Ok(_) ->
            result.try(
              try_run(
                connection,
                "UPDATE todos SET title = ?, notes = ?, priority = ?, due = ?
                 WHERE id = ?",
                [
                  glite.text(trimmed),
                  glite.text(string.trim(notes)),
                  glite.int(shared.priority_to_int(priority)),
                  glite.nullable(due, glite.text),
                  glite.int(id),
                ],
              ),
              fn(_) { board(connection) },
            )
        }
      }
      publish(state, reply_to, result)
    }

    ToggleTodo(id, reply_to) -> {
      let result =
        result.try(
          try_run(connection, "UPDATE todos SET done = 1 - done WHERE id = ?", [
            glite.int(id),
          ]),
          fn(_) { board(connection) },
        )
      publish(state, reply_to, result)
    }

    DeleteTodo(id, reply_to) -> {
      let result =
        result.try(
          try_run(connection, "DELETE FROM todos WHERE id = ?", [
            glite.int(id),
          ]),
          fn(_) { board(connection) },
        )
      publish(state, reply_to, result)
    }

    MoveTodo(id, index, reply_to) -> {
      // Reuse the pure, shared reorder on the task's project siblings, then renumber positions to match it in 1 transaction, so an interruption cannot leave the stored order half-moved.
      let result = {
        use all <- result.try(list_all(connection))
        case list.find(all, fn(task) { task.id == id }) {
          Error(_) -> board(connection)
          Ok(task) -> {
            let siblings = shared.todos_in_project(all, task.project_id)
            let reordered = shared.move_todo(siblings, id, index)
            move_in_transaction(connection, reordered)
          }
        }
      }
      publish(state, reply_to, result)
    }

    Subscribe(subscriber, reply_to) -> {
      // The current board is sent at once, which covers any change made since the page was rendered or the stream dropped.
      case stamp(board(connection), state.revision) {
        Ok(current) -> subscriber.notify(current)
        Error(message) -> io.println("todo_store: " <> message)
      }
      process.send(reply_to, process.self())
      Some(State(..state, subscribers: [subscriber, ..state.subscribers]))
    }

    Shutdown(reply_to) -> {
      let _ = glite.disconnect(connection)
      process.send(reply_to, Nil)
      None
    }
  }
}

pub fn snapshot(store: Store) -> BoardResult {
  call(store, ListBoard)
}

pub fn add_project(store: Store, name: String) -> BoardResult {
  call(store, fn(reply_to) { AddProject(name:, reply_to:) })
}

pub fn delete_project(store: Store, id: Int) -> BoardResult {
  call(store, fn(reply_to) { DeleteProject(id:, reply_to:) })
}

pub fn add_todo(
  store: Store,
  title: String,
  project_id: Int,
  priority: Priority,
  due: Option(String),
  notes: String,
) -> BoardResult {
  call(store, fn(reply_to) {
    AddTodo(title:, project_id:, priority:, due:, notes:, reply_to:)
  })
}

pub fn edit_todo(
  store: Store,
  id: Int,
  title: String,
  notes: String,
  priority: Priority,
  due: Option(String),
) -> BoardResult {
  call(store, fn(reply_to) {
    EditTodo(id:, title:, notes:, priority:, due:, reply_to:)
  })
}

pub fn toggle_todo(store: Store, id: Int) -> BoardResult {
  call(store, fn(reply_to) { ToggleTodo(id:, reply_to:) })
}

pub fn move_todo(store: Store, id: Int, index: Int) -> BoardResult {
  call(store, fn(reply_to) { MoveTodo(id:, index:, reply_to:) })
}

pub fn delete_todo(store: Store, id: Int) -> BoardResult {
  call(store, fn(reply_to) { DeleteTodo(id:, reply_to:) })
}

/// Have `notify` called with the current board now, and after every change, for as long as the calling process lives. Returns the store process, so the caller can tell when a restart has dropped the subscription.
pub fn subscribe(store: Store, notify: fn(Board) -> Nil) -> Pid {
  let owner = process.self()
  call(store, fn(reply_to) { Subscribe(Subscriber(owner:, notify:), reply_to:) })
}
