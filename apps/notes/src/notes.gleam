//// The Gleam counterpart of the wt notes example: a server-only app that stores short text notes in SQLite and serves them as JSON. There is no shared or client package, because there is nothing to share and no page to hydrate.

import gleam/bit_array
import gleam/http.{Get, Post}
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

fn json_response(status: Int, body: json.Json) {
  ssr_shell.string_response(status, json.to_string(body), [
    #("Content-Type", "application/json; charset=utf-8"),
  ])
}

fn text_response(status: Int, body: String) {
  ssr_shell.string_response(status, body, [
    #("Content-Type", "text/plain; charset=utf-8"),
  ])
}

/// Handle a `POST /notes` request: read the body with a small headroom over the 2048 byte limit so an overlong note is rejected rather than truncated, trim it, and store what remains.
fn handle_post_note(connection: Connection, req: Request(HttpConnection)) {
  case mist.read_body(req, max_note_body_bytes + 1) {
    Error(mist.ExcessBody) -> text_response(400, "note is too large")
    Error(mist.MalformedBody) -> text_response(400, "read note")
    Ok(req) ->
      case bit_array.byte_size(req.body) > max_note_body_bytes {
        True -> text_response(400, "note is too large")
        False ->
          case bit_array.to_string(req.body) {
            Error(Nil) -> text_response(400, "note is not valid UTF-8")
            Ok(raw) ->
              case string.trim(raw) {
                "" -> text_response(400, "note is empty")
                body ->
                  case add_note(connection, body, ssr_shell.now_rfc3339()) {
                    Ok(note) -> json_response(201, note_to_json(note))
                    Error(message) ->
                      text_response(500, "save note: " <> message)
                  }
              }
          }
      }
  }
}

fn handle_request(connection: Connection, req: Request(HttpConnection)) {
  case req.path {
    "/" | "" ->
      case req.method {
        Get ->
          text_response(
            200,
            "notes example\nGET /notes\nPOST /notes (body is the note text)\n",
          )
        _ -> text_response(404, "Not found")
      }
    "/notes" ->
      case req.method {
        Get ->
          case list_notes(connection) {
            Ok(notes) -> json_response(200, json.array(notes, note_to_json))
            Error(message) -> text_response(500, "load notes: " <> message)
          }
        Post -> handle_post_note(connection, req)
        _ -> text_response(404, "Not found")
      }
    _ -> text_response(404, "Not found")
  }
}

pub fn main() {
  let assert Ok(connection) = sqlite_actor.connect_file(db_path)
    as "notes: could not open database"
  migrate(connection)
  ssr_shell.serve(4102, fn(req) { handle_request(connection, req) })
}
