//// Todos persisted in SQLite: a single process owns the only connection and everyone else asks it questions by message, so concurrent Mist handlers cannot race each other (or the connection). Mutations write to the database file first, then reply with the whole board re-read from SQLite, so a restart loses nothing.

import gleam/dynamic/decode
import gleam/erlang/process.{type Subject}
import gleam/int
import gleam/list
import gleam/option.{type Option, None}
import gleam/string
import shared.{
  type Board, type Priority, type Project, type Todo, Board, Project, Todo,
}
import simplifile
import sqlight.{type Connection}

const default_path = "data/todos.db"

pub opaque type Store {
  Store(subject: Subject(Message))
}

type Message {
  ListBoard(reply_to: Subject(Board))
  AddProject(name: String, reply_to: Subject(Board))
  DeleteProject(id: Int, reply_to: Subject(Board))
  AddTodo(
    title: String,
    project_id: Int,
    priority: Priority,
    due: Option(String),
    notes: String,
    reply_to: Subject(Board),
  )
  EditTodo(
    id: Int,
    title: String,
    notes: String,
    priority: Priority,
    due: Option(String),
    reply_to: Subject(Board),
  )
  ToggleTodo(id: Int, reply_to: Subject(Board))
  DeleteTodo(id: Int, reply_to: Subject(Board))
  MoveTodo(id: Int, index: Int, reply_to: Subject(Board))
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

  // The schema version is read before any table is created, so a version 1 file is recognised as version 1 and migrated, rather than being mistaken for a fresh database. Seeding happens only for a brand-new database (version 0), not for 1 emptied by deleting every todo: those are different states and only the first should get the starter tasks.
  case schema_version(connection) {
    0 -> {
      create_v2_schema(connection)
      run(connection, "INSERT INTO projects (name) VALUES (?)", [
        sqlight.text("Inbox"),
      ])
      insert_seed(
        connection,
        "Write the Gleam Tasks app",
        "Projects, priorities, due dates and notes now survive restarts in SQLite.",
        True,
        shared.Medium,
        None,
        0,
      )
      insert_seed(connection, "Ship it", "", False, shared.High, None, 1)
      exec(connection, "PRAGMA user_version = 2")
    }
    1 -> migrate_v1_to_v2(connection)
    2 -> create_v2_schema(connection)
    version ->
      panic as {
        "todo_store: unsupported schema version " <> int.to_string(version)
      }
  }

  connection
}

fn create_v2_schema(connection: Connection) -> Nil {
  exec(
    connection,
    "CREATE TABLE IF NOT EXISTS projects (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       name TEXT NOT NULL
     )",
  )
  exec(
    connection,
    "CREATE TABLE IF NOT EXISTS todos (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       title TEXT NOT NULL,
       notes TEXT NOT NULL DEFAULT '',
       done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)),
       priority INTEGER NOT NULL DEFAULT 1 CHECK (priority IN (0, 1, 2)),
       due TEXT,
       project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
       position INTEGER NOT NULL
     )",
  )
  exec(
    connection,
    "CREATE INDEX IF NOT EXISTS todos_project_position
       ON todos (project_id, position, id)",
  )
}

/// Migrate a version 1 database in 1 transaction: existing tasks keep their ids, order, and completion state, and land in a new Inbox project with neutral defaults for the new fields.
fn migrate_v1_to_v2(connection: Connection) -> Nil {
  exec(connection, "BEGIN IMMEDIATE")
  exec(
    connection,
    "CREATE TABLE IF NOT EXISTS projects (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       name TEXT NOT NULL
     )",
  )
  run(connection, "INSERT INTO projects (id, name) VALUES (1, ?)", [
    sqlight.text("Inbox"),
  ])
  // The table is rebuilt rather than altered, because SQLite refuses to add a REFERENCES column with a non-NULL default while foreign keys are on.
  exec(
    connection,
    "CREATE TABLE todos_v2 (
       id INTEGER PRIMARY KEY AUTOINCREMENT,
       title TEXT NOT NULL,
       notes TEXT NOT NULL DEFAULT '',
       done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)),
       priority INTEGER NOT NULL DEFAULT 1 CHECK (priority IN (0, 1, 2)),
       due TEXT,
       project_id INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
       position INTEGER NOT NULL
     )",
  )
  exec(
    connection,
    "INSERT INTO todos_v2 (id, title, notes, done, priority, due, project_id, position)
     SELECT id, title, '', done, 1, NULL, 1, position FROM todos",
  )
  exec(connection, "DROP TABLE todos")
  exec(connection, "ALTER TABLE todos_v2 RENAME TO todos")
  exec(
    connection,
    "CREATE INDEX IF NOT EXISTS todos_project_position
       ON todos (project_id, position, id)",
  )
  exec(connection, "PRAGMA user_version = 2")
  exec(connection, "COMMIT")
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
  notes: String,
  done: Bool,
  priority: Priority,
  due: Option(String),
  position: Int,
) -> Nil {
  run(
    connection,
    "INSERT INTO todos (title, notes, done, priority, due, project_id, position)
     VALUES (?, ?, ?, ?, ?, 1, ?)",
    [
      sqlight.text(title),
      sqlight.text(notes),
      sqlight.bool(done),
      sqlight.int(shared.priority_to_int(priority)),
      sqlight.nullable(sqlight.text, due),
      sqlight.int(position),
    ],
  )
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

fn list_projects(connection: Connection) -> List(Project) {
  let project_decoder = {
    use id <- decode.field(0, decode.int)
    use name <- decode.field(1, decode.string)
    decode.success(Project(id:, name:))
  }
  let assert Ok(projects) =
    sqlight.query(
      "SELECT id, name FROM projects ORDER BY id",
      on: connection,
      with: [],
      expecting: project_decoder,
    )
    as "todo_store: could not list projects"
  projects
}

fn list_all(connection: Connection) -> List(Todo) {
  let todo_decoder = {
    use id <- decode.field(0, decode.int)
    use title <- decode.field(1, decode.string)
    use notes <- decode.field(2, decode.string)
    use done <- decode.field(3, sqlight.decode_bool())
    use priority <- decode.field(4, decode.int)
    use due <- decode.field(5, decode.optional(decode.string))
    use project_id <- decode.field(6, decode.int)
    decode.success(Todo(
      id:,
      title:,
      notes:,
      done:,
      priority: shared.priority_from_int(priority),
      due: shared.valid_due(due),
      project_id:,
    ))
  }
  let assert Ok(todos) =
    sqlight.query(
      "SELECT id, title, notes, done, priority, due, project_id
       FROM todos ORDER BY project_id, position, id",
      on: connection,
      with: [],
      expecting: todo_decoder,
    )
    as "todo_store: could not list todos"
  todos
}

fn board(connection: Connection) -> Board {
  Board(todos: list_all(connection), projects: list_projects(connection))
}

/// Resolve the requested project, falling back to the first project when the request names a project that no longer exists, because a stale form must not crash the store with a foreign-key failure.
fn resolve_project(connection: Connection, requested: Int) -> Int {
  let projects = list_projects(connection)
  case list.any(projects, fn(project) { project.id == requested }) {
    True -> requested
    False -> list.first(projects) |> fn(r) { result_to_id(r) }
  }
}

fn result_to_id(result: Result(Project, Nil)) -> Int {
  case result {
    Ok(project) -> project.id
    Error(_) -> -1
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
          run(connection, "INSERT INTO projects (name) VALUES (?)", [
            sqlight.text(trimmed),
          ])
          process.send(reply_to, board(connection))
          loop(subject, state)
        }
      }

    DeleteProject(id, reply_to) -> {
      // The final project is never deleted, so a board always has somewhere for new tasks to go. The cascade removes its tasks.
      case list.length(list_projects(connection)) > 1 {
        True ->
          run(connection, "DELETE FROM projects WHERE id = ?", [
            sqlight.int(id),
          ])
        False -> Nil
      }
      process.send(reply_to, board(connection))
      loop(subject, state)
    }

    AddTodo(title, project_id, priority, due, notes, reply_to) ->
      case string.trim(title) {
        "" -> {
          process.send(reply_to, board(connection))
          loop(subject, state)
        }
        trimmed -> {
          let project = resolve_project(connection, project_id)
          run(
            connection,
            "INSERT INTO todos (title, notes, done, priority, due, project_id, position)
             SELECT ?, ?, ?, ?, ?, ?,
                    COALESCE((SELECT MAX(position) FROM todos WHERE project_id = ?), -1) + 1",
            [
              sqlight.text(trimmed),
              sqlight.text(string.trim(notes)),
              sqlight.bool(False),
              sqlight.int(shared.priority_to_int(priority)),
              sqlight.nullable(sqlight.text, shared.valid_due(due)),
              sqlight.int(project),
              sqlight.int(project),
            ],
          )
          process.send(reply_to, board(connection))
          loop(subject, state)
        }
      }

    EditTodo(id, title, notes, priority, due, reply_to) -> {
      let current =
        list_all(connection)
        |> list.find(fn(task) { task.id == id })
      case current {
        Error(_) -> Nil
        Ok(task) -> {
          let effective_title = case string.trim(title) {
            "" -> task.title
            trimmed -> trimmed
          }
          run(
            connection,
            "UPDATE todos SET title = ?, notes = ?, priority = ?, due = ?
             WHERE id = ?",
            [
              sqlight.text(effective_title),
              sqlight.text(string.trim(notes)),
              sqlight.int(shared.priority_to_int(priority)),
              sqlight.nullable(sqlight.text, shared.valid_due(due)),
              sqlight.int(id),
            ],
          )
        }
      }
      process.send(reply_to, board(connection))
      loop(subject, state)
    }

    ToggleTodo(id, reply_to) -> {
      run(connection, "UPDATE todos SET done = 1 - done WHERE id = ?", [
        sqlight.int(id),
      ])
      process.send(reply_to, board(connection))
      loop(subject, state)
    }

    DeleteTodo(id, reply_to) -> {
      run(connection, "DELETE FROM todos WHERE id = ?", [sqlight.int(id)])
      process.send(reply_to, board(connection))
      loop(subject, state)
    }

    MoveTodo(id, index, reply_to) -> {
      // Reuse the pure, shared reorder on the task's project siblings, then renumber positions to match it – all in 1 transaction so an interruption cannot leave the stored order half-moved.
      let all = list_all(connection)
      case list.find(all, fn(task) { task.id == id }) {
        Error(_) -> Nil
        Ok(task) -> {
          let siblings = shared.todos_in_project(all, task.project_id)
          let reordered = shared.move_todo(siblings, id, index)
          exec(connection, "BEGIN IMMEDIATE")
          let _ =
            list.index_map(reordered, fn(item, position) {
              run(connection, "UPDATE todos SET position = ? WHERE id = ?", [
                sqlight.int(position),
                sqlight.int(item.id),
              ])
            })
          exec(connection, "COMMIT")
        }
      }
      process.send(reply_to, board(connection))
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

pub fn snapshot(store: Store) -> Board {
  call(store, ListBoard)
}

pub fn add_project(store: Store, name: String) -> Board {
  call(store, fn(reply_to) { AddProject(name:, reply_to:) })
}

pub fn delete_project(store: Store, id: Int) -> Board {
  call(store, fn(reply_to) { DeleteProject(id:, reply_to:) })
}

pub fn add_todo(
  store: Store,
  title: String,
  project_id: Int,
  priority: Priority,
  due: Option(String),
  notes: String,
) -> Board {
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
) -> Board {
  call(store, fn(reply_to) {
    EditTodo(id:, title:, notes:, priority:, due:, reply_to:)
  })
}

pub fn toggle_todo(store: Store, id: Int) -> Board {
  call(store, fn(reply_to) { ToggleTodo(id:, reply_to:) })
}

pub fn move_todo(store: Store, id: Int, index: Int) -> Board {
  call(store, fn(reply_to) { MoveTodo(id:, index:, reply_to:) })
}

pub fn delete_todo(store: Store, id: Int) -> Board {
  call(store, fn(reply_to) { DeleteTodo(id:, reply_to:) })
}
