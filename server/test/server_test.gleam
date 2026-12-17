import gleeunit
import gleeunit/should
import shared.{Todo}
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
}
