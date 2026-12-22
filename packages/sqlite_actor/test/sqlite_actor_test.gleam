import gleeunit
import gleeunit/should
import glite
import glite/decode as row
import simplifile
import sqlite_actor

pub fn main() -> Nil {
  gleeunit.main()
}

const table = "CREATE TABLE items (name TEXT NOT NULL)"

fn connection() {
  let assert Ok(connection) = sqlite_actor.connect_memory()
  connection
}

pub fn migrations_apply_once_and_report_the_previous_version_test() {
  let db = connection()
  sqlite_actor.migrate(db, [#(1, table)]) |> should.equal(Ok(0))
  // Running the same step again would fail, as the table exists.
  sqlite_actor.migrate(db, [#(1, table)]) |> should.equal(Ok(1))
  sqlite_actor.migrate(db, [
    #(1, table),
    #(2, "ALTER TABLE items ADD COLUMN size INTEGER"),
  ])
  |> should.equal(Ok(1))
  sqlite_actor.query_one_int(db, "PRAGMA user_version", [])
  |> should.equal(Ok(2))
}

pub fn a_newer_database_is_refused_test() {
  let db = connection()
  let assert Ok(_) = sqlite_actor.migrate(db, [#(2, table)])
  sqlite_actor.migrate(db, [#(1, table)])
  |> should.equal(Error("unsupported schema version 2"))
}

pub fn a_failed_step_does_not_advance_the_version_test() {
  let db = connection()
  sqlite_actor.migrate(db, [#(1, table), #(2, "NOT SQL")]) |> should.be_error
  sqlite_actor.query_one_int(db, "PRAGMA user_version", [])
  |> should.equal(Ok(1))
}

pub fn statements_report_changed_rows_and_errors_test() {
  let db = connection()
  let assert Ok(_) = sqlite_actor.migrate(db, [#(1, table)])
  sqlite_actor.exec(db, "INSERT INTO items VALUES (?), (?)", [
    glite.text("a"),
    glite.text("b"),
  ])
  |> should.equal(Ok(2))
  sqlite_actor.query(
    db,
    "SELECT name FROM items ORDER BY name",
    [],
    row.single(row.text),
  )
  |> should.equal(Ok(["a", "b"]))
  sqlite_actor.exec(db, "INSERT INTO missing VALUES (1)", []) |> should.be_error
}

pub fn connecting_creates_the_parent_directory_test() {
  let dir = "build/test_data"
  let _ = simplifile.delete(dir)
  sqlite_actor.connect_file(dir <> "/nested/test.db") |> should.be_ok
  simplifile.is_file(dir <> "/nested/test.db") |> should.equal(Ok(True))
  let _ = simplifile.delete(dir)
}
