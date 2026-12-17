import gleeunit
import gleeunit/should
import shared.{Todo}
import simplifile
import todo_store

pub fn main() -> Nil {
  gleeunit.main()
}

// gleeunit test functions end in `_test`
pub fn hello_world_test() {
  let name = "Joe"
  let greeting = "Hello, " <> name <> "!"

  assert greeting == "Hello, Joe!"
}

pub fn todo_store_crud_test() {
  let store = todo_store.start_at(":memory:")

  todo_store.list_todos(store)
  |> should.equal([
    Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
    Todo(id: 2, title: "Ship it", done: False),
  ])

  todo_store.add_todo(store, "  Buy milk  ")
  |> should.equal([
    Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
    Todo(id: 2, title: "Ship it", done: False),
    Todo(id: 3, title: "Buy milk", done: False),
  ])

  // Blank titles are ignored, not stored.
  todo_store.add_todo(store, "   ")
  |> should.equal(todo_store.list_todos(store))

  todo_store.toggle_todo(store, 2)
  |> should.equal([
    Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
    Todo(id: 2, title: "Ship it", done: True),
    Todo(id: 3, title: "Buy milk", done: False),
  ])

  todo_store.move_todo(store, 3, 0)
  |> should.equal([
    Todo(id: 3, title: "Buy milk", done: False),
    Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
    Todo(id: 2, title: "Ship it", done: True),
  ])

  todo_store.move_todo(store, 3, 2)
  |> should.equal([
    Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
    Todo(id: 2, title: "Ship it", done: True),
    Todo(id: 3, title: "Buy milk", done: False),
  ])

  todo_store.delete_todo(store, 1)
  |> should.equal([
    Todo(id: 2, title: "Ship it", done: True),
    Todo(id: 3, title: "Buy milk", done: False),
  ])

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
  let _ = todo_store.add_todo(store, "Buy milk")
  let _ = todo_store.toggle_todo(store, 2)
  let _ = todo_store.move_todo(store, 3, 0)
  todo_store.stop(store)

  // A fresh store on the same file sees the same rows, in the same order.
  let restarted = todo_store.start_at(path)
  todo_store.list_todos(restarted)
  |> should.equal([
    Todo(id: 3, title: "Buy milk", done: False),
    Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
    Todo(id: 2, title: "Ship it", done: True),
  ])

  // And the id sequence persisted too: the next todo gets id 4, not 3 again.
  todo_store.add_todo(restarted, "After restart")
  |> should.equal([
    Todo(id: 3, title: "Buy milk", done: False),
    Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
    Todo(id: 2, title: "Ship it", done: True),
    Todo(id: 4, title: "After restart", done: False),
  ])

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

  // Restarting an emptied database must not resurrect the seed todos, and
  // the next id continues the sequence instead of reusing 1 or 2.
  let restarted = todo_store.start_at(path)
  todo_store.list_todos(restarted) |> should.equal([])
  todo_store.add_todo(restarted, "Only task")
  |> should.equal([Todo(id: 3, title: "Only task", done: False)])

  todo_store.stop(restarted)
  remove_db_files(path)
}
