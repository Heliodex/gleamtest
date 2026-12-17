//// Todos persisted in SQLite: a single process owns the only connection and everyone else asks it questions by message, so concurrent Mist handlers cannot race each other (or the connection). Mutations write to the database file first, then reply with the whole board re-read from SQLite, so a restart loses nothing.
//// Runtime SQL failures are returned as errors to the caller, rather than crashing the store process. Startup failures still fail loudly, because a server with no usable database cannot serve anything.
//// The glite driver reports a locked database as a typed Busy error, unlike the previous sqlight/esqlite driver, whose busy step crashed the calling process. The actor is retained because it serialises board reads and mutations in 1 place.

import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None}
import gleam/result
import gleam/string
import glite.{type Connection, Database, RolledBack}
import glite/config
import glite/decode as row
import glite/error as glite_error
import glite/tx
import shared.{
  type Board, type Priority, type Project, type Todo, Board, Project, Todo,
}
import simplifile

const default_path = "data/todos.db"

pub opaque type Store {
  Store(subject: Subject(Message))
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
  Shutdown(reply_to: Subject(Nil))
}

type State {
  State(connection: Connection)
}

/// Start a store on the default database file, `data/todos.db` relative to the server's working directory (where `dev.sh` runs it from).
pub fn start() -> Store {
  start_at(default_path)
}

/// Start a store on the SQLite file at `path`, creating it (and its parent directory) if needed. `":memory:"` gives a private in-memory database, which is what tests use. The connection is opened and migrated by the caller – so a bad path fails loudly here, at startup – then handed to the store process, which is its only user from then on.
pub fn start_at(path: String) -> Store {
  let connection = open_and_init(path)

  // The store's subject must be created by the store process itself (only the owner may receive on it), so it bootstraps itself out over a temporary subject we own.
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

/// Close the connection and stop the store process. Mostly for tests that restart a store on the same file to prove the data survived.
pub fn stop(store: Store) -> Nil {
  call(store, Shutdown)
}

fn db_error(error: glite_error.Error) -> String {
  glite_error.describe(error)
}

fn open_and_init(path: String) -> Connection {
  case path == ":memory:" {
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

  let cfg = case path == ":memory:" {
    True -> config.memory()
    False -> config.new(path)
  }
  let assert Ok(connection) = glite.connect(cfg)
    as "todo_store: could not open database"

  // The schema version is read before any table is created, so a version 1 file is recognised as version 1 and migrated, rather than being mistaken for a brand-new database. Seeding happens only for a brand-new database (version 0), not for 1 emptied by deleting every todo: those are different states and only the first should get the starter tasks.
  let _ = case glite.user_version(connection) {
    Ok(0) -> {
      script(connection, schema_sql())
      let assert Ok(_) =
        glite.exec(connection, "INSERT INTO projects (name) VALUES (?)", [
          glite.text("Inbox"),
        ])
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
      let assert Ok(_) = glite.set_user_version(connection, 2)
      Nil
    }
    Ok(1) -> migrate_v1_to_v2(connection)
    Ok(2) -> script(connection, schema_sql())
    Ok(version) ->
      panic as {
        "todo_store: unsupported schema version " <> int.to_string(version)
      }
    Error(error) ->
      panic as {
        "todo_store: could not read schema version: " <> db_error(error)
      }
  }

  connection
}

fn schema_sql() -> String {
  "CREATE TABLE IF NOT EXISTS projects (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     name TEXT NOT NULL
   );
   CREATE TABLE IF NOT EXISTS todos (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     title TEXT NOT NULL,
     notes TEXT NOT NULL DEFAULT '',
     done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)),
     priority INTEGER NOT NULL DEFAULT 1 CHECK (priority IN (0, 1, 2)),
     due TEXT,
     project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
     position INTEGER NOT NULL
   );
   CREATE INDEX IF NOT EXISTS todos_project_position
     ON todos (project_id, position, id);"
}

/// Migrate a version 1 database in 1 transaction: existing tasks keep their ids, order, and completion state, and land in a new Inbox project with neutral defaults for the new fields.
fn migrate_v1_to_v2(connection: Connection) -> Nil {
  // The table is rebuilt rather than altered, because SQLite refuses to add a REFERENCES column with a non-NULL default while foreign keys are on.
  script(
    connection,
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
     COMMIT;",
  )
  let assert Ok(_) = glite.set_user_version(connection, 2)
  Nil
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

fn parent_dir(path: String) -> String {
  let parts = string.split(path, "/")
  list.take(parts, list.length(parts) - 1) |> string.join("/")
}

fn script(connection: Connection, sql: String) -> Nil {
  let assert Ok(_) = glite.exec_script(connection, sql)
    as "todo_store: schema statement failed"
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
      result.map(list_all(connection), fn(todos) { Board(todos:, projects:) })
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

fn loop(subject: Subject(Message), state: State) -> Nil {
  let connection = state.connection
  case process.receive_forever(subject) {
    ListBoard(reply_to) -> {
      process.send(reply_to, board(connection))
      loop(subject, state)
    }

    AddProject(name, reply_to) ->
      case string.trim(name) {
        "" -> {
          process.send(reply_to, board(connection))
          loop(subject, state)
        }
        trimmed -> {
          let result =
            result.try(
              try_run(connection, "INSERT INTO projects (name) VALUES (?)", [
                glite.text(trimmed),
              ]),
              fn(_) { board(connection) },
            )
          process.send(reply_to, result)
          loop(subject, state)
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
      process.send(reply_to, result)
      loop(subject, state)
    }

    AddTodo(title, project_id, priority, due, notes, reply_to) ->
      case string.trim(title) {
        "" -> {
          process.send(reply_to, board(connection))
          loop(subject, state)
        }
        trimmed -> {
          let result = {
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
                  glite.nullable(shared.valid_due(due), glite.text),
                  glite.int(project),
                  glite.int(project),
                ],
              ),
              fn(_) { board(connection) },
            )
          }
          process.send(reply_to, result)
          loop(subject, state)
        }
      }

    EditTodo(id, title, notes, priority, due, reply_to) -> {
      let result = {
        use all <- result.try(list_all(connection))
        case list.find(all, fn(task) { task.id == id }) {
          Error(_) -> board(connection)
          Ok(task) -> {
            let effective_title = case string.trim(title) {
              "" -> task.title
              trimmed -> trimmed
            }
            result.try(
              try_run(
                connection,
                "UPDATE todos SET title = ?, notes = ?, priority = ?, due = ?
                 WHERE id = ?",
                [
                  glite.text(effective_title),
                  glite.text(string.trim(notes)),
                  glite.int(shared.priority_to_int(priority)),
                  glite.nullable(shared.valid_due(due), glite.text),
                  glite.int(id),
                ],
              ),
              fn(_) { board(connection) },
            )
          }
        }
      }
      process.send(reply_to, result)
      loop(subject, state)
    }

    ToggleTodo(id, reply_to) -> {
      let result =
        result.try(
          try_run(connection, "UPDATE todos SET done = 1 - done WHERE id = ?", [
            glite.int(id),
          ]),
          fn(_) { board(connection) },
        )
      process.send(reply_to, result)
      loop(subject, state)
    }

    DeleteTodo(id, reply_to) -> {
      let result =
        result.try(
          try_run(connection, "DELETE FROM todos WHERE id = ?", [
            glite.int(id),
          ]),
          fn(_) { board(connection) },
        )
      process.send(reply_to, result)
      loop(subject, state)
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
      process.send(reply_to, result)
      loop(subject, state)
    }

    Shutdown(reply_to) -> {
      let _ = glite.disconnect(connection)
      process.send(reply_to, Nil)
      Nil
    }
  }
}

fn call(store: Store, make_message: fn(Subject(a)) -> Message) -> a {
  let reply_to = process.new_subject()
  process.send(store.subject, make_message(reply_to))
  // Glite calls can wait up to their 10s call timeout on a locked database, so replies are awaited for longer than that.
  let assert Ok(value) = process.receive(reply_to, 15_000)
  value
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
