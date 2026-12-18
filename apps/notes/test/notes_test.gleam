import gleam/int
import gleam/list
import gleeunit
import gleeunit/should
import glite
import glite/config
import notes.{type Note, Note}

pub fn main() -> Nil {
  gleeunit.main()
}

fn memory_connection() -> glite.Connection {
  let assert Ok(connection) = glite.connect(config.memory())
  notes.migrate(connection)
  connection
}

fn unwrap_notes(result: Result(List(Note), String)) -> List(Note) {
  let assert Ok(stored) = result
  stored
}

fn unwrap_note(result: Result(Note, String)) -> Note {
  let assert Ok(note) = result
  note
}

fn timestamp_at(second: Int) -> String {
  let seconds = case second < 10 {
    True -> "0" <> int.to_string(second)
    False -> int.to_string(second)
  }
  "2026-01-01T00:00:" <> seconds <> "Z"
}

pub fn empty_store_lists_no_notes_test() {
  let connection = memory_connection()
  notes.list_notes(connection) |> unwrap_notes |> should.equal([])
  let assert Ok(_) = glite.disconnect(connection)
}

pub fn add_and_list_orders_by_created_at_test() {
  let connection = memory_connection()

  // The notes are added out of chronological order, so the listed order can only come from the created_at ordering.
  let second =
    unwrap_note(notes.add_note(connection, "second", timestamp_at(2)))
  let first = unwrap_note(notes.add_note(connection, "first", timestamp_at(1)))
  let third = unwrap_note(notes.add_note(connection, "third", timestamp_at(3)))

  second
  |> should.equal(Note(id: 1, body: "second", created_at: timestamp_at(2)))
  notes.list_notes(connection)
  |> unwrap_notes
  |> should.equal([first, second, third])

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn store_keeps_body_as_given_test() {
  let connection = memory_connection()

  // Trimming happens in the handler, so the store keeps the body exactly as passed.
  let note =
    unwrap_note(notes.add_note(connection, "  padded  ", timestamp_at(1)))
  note.body |> should.equal("  padded  ")
  notes.list_notes(connection) |> unwrap_notes |> should.equal([note])

  let assert Ok(_) = glite.disconnect(connection)
}

pub fn migrate_is_idempotent_test() {
  let connection = memory_connection()
  let note = unwrap_note(notes.add_note(connection, "kept", timestamp_at(1)))

  // A second migrate sees user_version 1 and must leave the stored notes alone.
  notes.migrate(connection)
  notes.list_notes(connection) |> unwrap_notes |> should.equal([note])

  let assert Ok(_) = glite.disconnect(connection)
}

fn add_numbered_notes(connection: glite.Connection, number: Int) -> Nil {
  case number > 55 {
    True -> Nil
    False -> {
      let _ =
        unwrap_note(notes.add_note(
          connection,
          "note " <> int.to_string(number),
          timestamp_at(number),
        ))
      add_numbered_notes(connection, number + 1)
    }
  }
}

pub fn add_prunes_to_newest_50_test() {
  let connection = memory_connection()

  add_numbered_notes(connection, 1)

  let stored = notes.list_notes(connection) |> unwrap_notes
  list.length(stored) |> should.equal(50)
  list.contains(
    stored,
    Note(id: 1, body: "note 1", created_at: timestamp_at(1)),
  )
  |> should.be_false()
  stored
  |> list.first
  |> should.equal(Ok(Note(id: 6, body: "note 6", created_at: timestamp_at(6))))
  stored
  |> list.last
  |> should.equal(
    Ok(Note(id: 55, body: "note 55", created_at: timestamp_at(55))),
  )

  let assert Ok(_) = glite.disconnect(connection)
}
