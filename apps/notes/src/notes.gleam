//// The Gleam counterpart of the wt notes example: a server-only app that stores short text notes in SQLite and serves them as JSON. There is no shared or client package, because there is nothing to share and no page to hydrate.

import gleam/http/request.{type Request}
import gleam/json
import gleam/result
import gleam/string
import glite.{type Connection, Database, RolledBack}
import glite/decode as row
import glite/error as glite_error
import glite/tx
import mist.{type Connection as HttpConnection}
import sqlite_actor
import ssr_shell

const db_path = "data/notes.db"

const max_note_body_bytes = 2048

const max_notes = 50

const schema_version = 1

/// A single stored note, as served in the JSON responses.
pub type Note {
  Note(id: Int, body: String, created_at: String)
}

/// Create the schema if needed: a fresh database gets the table and `user_version` 1, while a version 1 database keeps its notes and only has the table creation repeated harmlessly. Any other version panics, because a server must not guess at a schema it does not understand.
pub fn migrate(connection: Connection) -> Nil {
  let assert Ok(_) =
    sqlite_actor.migrate(connection, [#(schema_version, schema_sql())])
    as "notes: migration failed"
  Nil
}

fn schema_sql() -> String {
  "CREATE TABLE IF NOT EXISTS notes (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     body TEXT NOT NULL,
     created_at TEXT NOT NULL
   );"
}

fn db_error(error: glite_error.Error) -> String {
  glite_error.describe(error)
}

/// List every stored note, oldest first.
pub fn list_notes(connection: Connection) -> Result(List(Note), String) {
  let note_decoder = {
    use id <- row.element(0, row.int)
    use body <- row.element(1, row.text)
    use created_at <- row.element(2, row.text)
    row.success(Note(id:, body:, created_at:))
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT id, body, created_at FROM notes ORDER BY created_at ASC, id ASC",
      [],
      note_decoder,
    ),
    db_error,
  )
}

/// Store a note as given (trimming is the handler's job) and keep only the newest 50, as 1 immediate transaction so the insert and the prune commit or roll back together.
pub fn add_note(
  connection: Connection,
  body: String,
  created_at: String,
) -> Result(Note, String) {
  let outcome =
    glite.transaction(connection, glite.Immediate, fn(tx) {
      use id <- result.try(result.map_error(
        tx.query_one(
          tx,
          "INSERT INTO notes (body, created_at) VALUES (?, ?) RETURNING id",
          [glite.text(body), glite.text(created_at)],
          row.single(row.int),
        ),
        db_error,
      ))
      use _ <- result.try(result.map_error(
        tx.exec(
          tx,
          "DELETE FROM notes WHERE id NOT IN (
               SELECT id FROM notes ORDER BY created_at DESC, id DESC LIMIT ?
             )",
          [glite.int(max_notes)],
        ),
        db_error,
      ))
      Ok(Note(id:, body:, created_at:))
    })
  case outcome {
    Ok(note) -> Ok(note)
    Error(RolledBack(message)) -> Error(message)
    Error(Database(error)) -> Error(db_error(error))
  }
}

fn note_to_json(note: Note) -> json.Json {
  json.object([
    #("id", json.int(note.id)),
    #("body", json.string(note.body)),
    #("created_at", json.string(note.created_at)),
  ])
}

fn text_response(status: Int, body: String) {
  ssr_shell.string_response(status, body, [
    #("Content-Type", "text/plain; charset=utf-8"),
  ])
}

/// Handle a `POST /notes` request: read the body with the strict 2048 byte limit so an overlong note is rejected rather than truncated, trim it, and store what remains.
fn handle_post_note(connection: Connection, req: Request(HttpConnection)) {
  case ssr_shell.read_text_body(req, max_note_body_bytes) {
    Error(ssr_shell.BodyTooLarge) -> text_response(400, "note is too large")
    Error(ssr_shell.BodyNotUtf8) ->
      text_response(400, "note is not valid UTF-8")
    Error(ssr_shell.BodyUnreadable) -> text_response(400, "read note")
    Ok(raw) ->
      case string.trim(raw) {
        "" -> text_response(400, "note is empty")
        body ->
          case add_note(connection, body, ssr_shell.now_rfc3339()) {
            Ok(note) -> ssr_shell.json_response(201, note_to_json(note))
            Error(message) -> text_response(500, "save note: " <> message)
          }
      }
  }
}

fn routes(connection: Connection) -> List(ssr_shell.Route(HttpConnection)) {
  [
    ssr_shell.route("GET", "/", fn(_, _) {
      text_response(
        200,
        "notes example\nGET /notes\nPOST /notes (body is the note text)\n",
      )
    }),
    ssr_shell.route("GET", "/notes", fn(_, _) {
      case list_notes(connection) {
        Ok(notes) ->
          ssr_shell.json_response(200, json.array(notes, note_to_json))
        Error(message) -> text_response(500, "load notes: " <> message)
      }
    }),
    ssr_shell.route("POST", "/notes", fn(req, _) {
      handle_post_note(connection, req)
    }),
  ]
}

fn handle_request(connection: Connection, req: Request(HttpConnection)) {
  ssr_shell.dispatch(routes(connection), req, fn(_) {
    text_response(404, "Not found")
  })
}

pub fn main() {
  let assert Ok(connection) = sqlite_actor.connect_file(db_path)
    as "notes: could not open database"
  migrate(connection)
  ssr_shell.serve(4102, fn(req) { handle_request(connection, req) })
}
