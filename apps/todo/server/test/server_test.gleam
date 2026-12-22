import gleam/erlang/process
import gleam/http
import gleam/http/request
import gleam/option.{None, Some}
import gleam/string
import gleeunit
import gleeunit/should
import glite
import glite/config
import page
import server
import shared.{
  type Board, type Project, type Todo as TodoType, Board, High, Medium, Project,
  Todo,
}
import simplifile
import ssr_shell
import todo_store

pub fn main() -> Nil {
  gleeunit.main()
}

fn task(id: Int, title: String, done: Bool) -> TodoType {
  Todo(
    id:,
    title:,
    notes: "",
    done:,
    priority: Medium,
    due: None,
    project_id: 1,
  )
}

fn inbox() -> Project {
  Project(id: 1, name: "Inbox")
}

fn seed_one() -> TodoType {
  Todo(
    ..task(1, "Write the Gleam Tasks app", True),
    notes: "Projects, priorities, due dates and notes now survive restarts in SQLite.",
  )
}

fn seed_two() -> TodoType {
  Todo(..task(2, "Ship it", False), priority: High)
}

fn board_with(todos: List(TodoType)) -> Board {
  Board(todos:, projects: [inbox()], revision: 0)
}

fn unwrap_board(result: todo_store.BoardResult) -> Board {
  let assert Ok(board) = result
  // Revisions depend on the clock, so comparisons leave them out.
  Board(..board, revision: 0)
}

// gleeunit test functions end in `_test`
pub fn hello_world_test() {
  let name = "Joe"
  let greeting = "Hello, " <> name <> "!"

  assert greeting == "Hello, Joe!"
}

pub fn todo_store_crud_test() {
  let store = todo_store.start_at(":memory:")

  todo_store.snapshot(store)
  |> unwrap_board
  |> should.equal(board_with([seed_one(), seed_two()]))

  todo_store.add_todo(store, "  Buy milk  ", 1, Medium, None, "")
  |> unwrap_board
  |> should.equal(
    board_with([seed_one(), seed_two(), task(3, "Buy milk", False)]),
  )

  // Blank titles are refused with the shared message, and nothing is stored.
  let before = todo_store.snapshot(store)
  todo_store.add_todo(store, "   ", 1, Medium, None, "")
  |> should.equal(Error(shared.empty_title_message))
  todo_store.snapshot(store) |> should.equal(before)

  todo_store.toggle_todo(store, 2)
  |> unwrap_board
  |> should.equal(
    board_with([
      seed_one(),
      Todo(..seed_two(), done: True),
      task(3, "Buy milk", False),
    ]),
  )

  todo_store.move_todo(store, 3, 0)
  |> unwrap_board
  |> should.equal(
    board_with([
      task(3, "Buy milk", False),
      seed_one(),
      Todo(..seed_two(), done: True),
    ]),
  )

  todo_store.move_todo(store, 3, 2)
  |> unwrap_board
  |> should.equal(
    board_with([
      seed_one(),
      Todo(..seed_two(), done: True),
      task(3, "Buy milk", False),
    ]),
  )

  todo_store.delete_todo(store, 1)
  |> unwrap_board
  |> should.equal(
    board_with([Todo(..seed_two(), done: True), task(3, "Buy milk", False)]),
  )

  todo_store.stop(store)
}

fn remove_db_files(path: String) -> Nil {
  let _ = simplifile.delete_file(at: path)
  let _ = simplifile.delete_file(at: path <> "-wal")
  let _ = simplifile.delete_file(at: path <> "-shm")
  Nil
}

pub fn todo_store_survives_restart_test() {
  let path = "build/test-todos.db"
  remove_db_files(path)

  let store = todo_store.start_at(path)
  let _ = todo_store.add_todo(store, "Buy milk", 1, Medium, None, "oat")
  let _ = todo_store.toggle_todo(store, 2)
  let _ = todo_store.move_todo(store, 3, 0)
  todo_store.stop(store)

  // A fresh store on the same file sees the same rows, in the same order.
  let restarted = todo_store.start_at(path)
  todo_store.snapshot(restarted)
  |> unwrap_board
  |> should.equal(
    board_with([
      Todo(..task(3, "Buy milk", False), notes: "oat"),
      seed_one(),
      Todo(..seed_two(), done: True),
    ]),
  )

  // And the id sequence persisted too: the next todo gets id 4, not 3 again.
  todo_store.add_todo(restarted, "After restart", 1, Medium, None, "")
  |> unwrap_board
  |> should.equal(
    board_with([
      Todo(..task(3, "Buy milk", False), notes: "oat"),
      seed_one(),
      Todo(..seed_two(), done: True),
      task(4, "After restart", False),
    ]),
  )

  todo_store.stop(restarted)
  remove_db_files(path)
}

pub fn todo_store_emptied_db_is_not_reseeded_test() {
  let path = "build/test-todos-empty.db"
  remove_db_files(path)

  let store = todo_store.start_at(path)
  let _ = todo_store.delete_todo(store, 1)
  let _ = todo_store.delete_todo(store, 2)
  todo_store.stop(store)

  // Restarting an emptied database must not resurrect the seed todos, and the next id continues the sequence instead of reusing 1 or 2.
  let restarted = todo_store.start_at(path)
  todo_store.snapshot(restarted) |> unwrap_board |> should.equal(board_with([]))
  todo_store.add_todo(restarted, "Only task", 1, Medium, None, "")
  |> unwrap_board
  |> should.equal(board_with([task(3, "Only task", False)]))

  todo_store.stop(restarted)
  remove_db_files(path)
}

pub fn todo_store_migrates_v1_test() {
  let path = "build/test-todos-v1.db"
  remove_db_files(path)

  // Build a version 1 file directly: the old schema, 2 rows out of id order by position, and user_version 1.
  let assert Ok(conn) = glite.connect(config.new(path))
  let assert Ok(_) =
    glite.exec_script(
      conn,
      "CREATE TABLE todos (
         id INTEGER PRIMARY KEY AUTOINCREMENT,
         title TEXT NOT NULL,
         done INTEGER NOT NULL DEFAULT 0 CHECK (done IN (0, 1)),
         position INTEGER NOT NULL
       );
       INSERT INTO todos (id, title, done, position) VALUES (5, 'later row', 0, 7);
       INSERT INTO todos (id, title, done, position) VALUES (6, 'earlier row', 1, 3);",
    )
  let assert Ok(_) = glite.set_user_version(conn, 1)
  let assert Ok(_) = glite.disconnect(conn)

  let store = todo_store.start_at(path)
  todo_store.snapshot(store)
  |> unwrap_board
  |> should.equal(
    board_with([
      task(6, "earlier row", True),
      task(5, "later row", False),
    ]),
  )

  // The id sequence survives migration too: the next id is 7.
  todo_store.add_todo(store, "after migration", 1, Medium, None, "")
  |> unwrap_board
  |> should.equal(
    board_with([
      task(6, "earlier row", True),
      task(5, "later row", False),
      task(7, "after migration", False),
    ]),
  )

  todo_store.stop(store)
  remove_db_files(path)
}

pub fn todo_store_projects_and_edit_test() {
  let store = todo_store.start_at(":memory:")

  todo_store.add_project(store, "  Work  ")
  |> unwrap_board
  |> should.equal(Board(
    todos: [seed_one(), seed_two()],
    projects: [
      inbox(),
      Project(id: 2, name: "Work"),
    ],
    revision: 0,
  ))

  // Blank project names are refused with the shared message, and nothing is stored.
  let before_projects = todo_store.snapshot(store)
  todo_store.add_project(store, "   ")
  |> should.equal(Error(shared.empty_project_name_message))
  todo_store.snapshot(store) |> should.equal(before_projects)

  let work_report =
    Todo(
      ..task(3, "Report", False),
      notes: "prepare figures",
      priority: High,
      due: Some("2027-03-01"),
      project_id: 2,
    )
  todo_store.add_todo(
    store,
    "Report",
    2,
    High,
    Some("2027-03-01"),
    "prepare figures",
  )
  |> unwrap_board
  |> should.equal(Board(
    todos: [seed_one(), seed_two(), work_report],
    projects: [
      inbox(),
      Project(id: 2, name: "Work"),
    ],
    revision: 0,
  ))

  // A stale project id falls back to the first project instead of failing.
  todo_store.add_todo(store, "Fallback", 99, Medium, None, "")
  |> unwrap_board
  |> should.equal(Board(
    todos: [seed_one(), seed_two(), task(4, "Fallback", False), work_report],
    projects: [inbox(), Project(id: 2, name: "Work")],
    revision: 0,
  ))

  let edited =
    Todo(
      ..work_report,
      title: "Report v2",
      notes: "revised",
      due: Some("2027-04-02"),
    )
  todo_store.edit_todo(
    store,
    3,
    "Report v2",
    "revised",
    High,
    Some("2027-04-02"),
  )
  |> unwrap_board
  |> should.equal(Board(
    todos: [seed_one(), seed_two(), task(4, "Fallback", False), edited],
    projects: [inbox(), Project(id: 2, name: "Work")],
    revision: 0,
  ))

  // Deleting a project deletes its tasks.
  todo_store.delete_project(store, 2)
  |> unwrap_board
  |> should.equal(
    board_with([seed_one(), seed_two(), task(4, "Fallback", False)]),
  )

  // The final project cannot be deleted.
  todo_store.delete_project(store, 1)
  |> unwrap_board
  |> should.equal(
    board_with([seed_one(), seed_two(), task(4, "Fallback", False)]),
  )

  todo_store.stop(store)
}

pub fn todo_store_moves_within_project_test() {
  let store = todo_store.start_at(":memory:")
  let _ = todo_store.add_project(store, "Work")
  let _ = todo_store.add_todo(store, "work one", 2, Medium, None, "")
  let _ = todo_store.add_todo(store, "work two", 2, Medium, None, "")

  // Moving a Work task to the top of Work leaves the Inbox order untouched.
  let assert Ok(board) = todo_store.move_todo(store, 4, 0)
  board.todos
  |> should.equal([
    seed_one(),
    seed_two(),
    Todo(..task(4, "work two", False), project_id: 2),
    Todo(..task(3, "work one", False), project_id: 2),
  ])

  todo_store.stop(store)
}

pub fn subscribers_get_the_current_board_and_then_each_change_test() {
  let store = todo_store.start_at(":memory:")
  let boards = process.new_subject()
  todo_store.subscribe(store, process.send(boards, _))
  let assert Ok(first) = process.receive(boards, 1000)

  let assert Ok(added) = todo_store.toggle_todo(store, 1)
  process.receive(boards, 1000) |> should.equal(Ok(added))
  { added.revision > first.revision } |> should.be_true

  // A refused change pushes nothing.
  let _ = todo_store.add_project(store, " ")
  process.receive(boards, 100) |> should.be_error
  todo_store.stop(store)
}

pub fn a_refused_form_post_shows_the_message_and_what_was_typed_test() {
  let store = todo_store.start_at(":memory:")
  let req =
    request.new()
    |> request.set_method(http.Post)
    |> request.set_path(page.add_todo_path)
  let response =
    server.respond(store, "2026-01-01", req, [
      #("title", " "),
      #("project_id", "1"),
      #("priority", "high"),
      #("due", ""),
      #("notes", "typed notes"),
    ])

  response.status |> should.equal(422)
  let html = ssr_shell.body_text(response)
  string.contains(html, "id=\"add-task-title-error\"") |> should.be_true
  string.contains(html, "value=\"typed notes\"") |> should.be_true
}
