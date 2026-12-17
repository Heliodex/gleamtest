//// In-memory task store: a single process owns the state and everyone else asks it questions by message, so concurrent Mist handlers can't race each other. Seeded with two todos so the server-rendered page isn't empty on first load.

import gleam/erlang/process.{type Subject}
import gleam/list
import gleam/string
import shared.{type Todo, Todo}

pub opaque type Store {
  Store(subject: Subject(Message))
}

type Message {
  ListTodos(reply_to: Subject(List(Todo)))
  AddTodo(title: String, reply_to: Subject(List(Todo)))
  ToggleTodo(id: Int, reply_to: Subject(List(Todo)))
  DeleteTodo(id: Int, reply_to: Subject(List(Todo)))
  MoveTodo(id: Int, index: Int, reply_to: Subject(List(Todo)))
}

type State {
  State(todos: List(Todo), next_id: Int)
}

pub fn start() -> Store {
  // The store's subject must be created by the store process itself (only
  // the owner may receive on it), so it bootstraps itself out over a
  // temporary subject we own.
  let bootstrap = process.new_subject()
  let _pid =
    process.spawn(fn() {
      let subject = process.new_subject()
      process.send(bootstrap, subject)
      loop(subject, initial_state())
    })
  let assert Ok(subject) = process.receive(bootstrap, 5000)
  Store(subject)
}

fn initial_state() -> State {
  State(
    todos: [
      Todo(id: 1, title: "Write the Gleam Tasks app", done: True),
      Todo(id: 2, title: "Ship it", done: False),
    ],
    next_id: 3,
  )
}

fn loop(subject: Subject(Message), state: State) -> Nil {
  case process.receive_forever(subject) {
    ListTodos(reply_to) -> {
      process.send(reply_to, state.todos)
      loop(subject, state)
    }

    AddTodo(title, reply_to) ->
      case string.trim(title) {
        "" -> {
          process.send(reply_to, state.todos)
          loop(subject, state)
        }
        trimmed -> {
          let task = Todo(id: state.next_id, title: trimmed, done: False)
          let todos = list.append(state.todos, [task])
          process.send(reply_to, todos)
          loop(subject, State(todos:, next_id: state.next_id + 1))
        }
      }

    ToggleTodo(id, reply_to) -> {
      let todos =
        list.map(state.todos, fn(task) {
          case task.id == id {
            True -> Todo(..task, done: !task.done)
            False -> task
          }
        })
      process.send(reply_to, todos)
      loop(subject, State(..state, todos:))
    }

    MoveTodo(id, index, reply_to) -> {
      let todos = shared.move_todo(state.todos, id, index)
      process.send(reply_to, todos)
      loop(subject, State(..state, todos:))
    }

    DeleteTodo(id, reply_to) -> {
      let todos = list.filter(state.todos, fn(task) { task.id != id })
      process.send(reply_to, todos)
      loop(subject, State(..state, todos:))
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
