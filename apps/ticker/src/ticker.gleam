//// The Gleam counterpart of the wt ticker example: a beat is recorded every 2 seconds (10 seconds in the wt original, shortened so the behaviour is visible without waiting), each beat enqueues a durable job, and the job is delivered by calling this app's own /jobs/beat endpoint over loopback HTTP. The wt supervisor provides the schedule and the job queue; here a spawned process and SQLite tables provide both.

import gleam/dynamic/decode
import gleam/erlang/process
import gleam/http/request.{type Request}
import gleam/int
import gleam/io
import gleam/json
import gleam/list
import gleam/result
import glite.{type Connection, Database, RolledBack}
import glite/decode as row
import glite/error as glite_error
import glite/tx
import http_client
import lustre/attribute
import lustre/element/html
import mist.{type Connection as MistConnection}
import sqlite_actor
import ssr_shell

const port = 4103

const slot_seconds = 2

/// How many times a job is delivered before it is given up on.
const max_attempts = 3

/// The most jobs delivered on 1 tick, so that a backlog does not hold up the beats for long.
const jobs_per_tick = 5

pub type Beat {
  Beat(slot: Int, at: String, level: String)
}

pub type Job {
  Job(id: Int, slot: Int, status: String, attempts: Int)
}

fn db_error(error: glite_error.Error) -> String {
  glite_error.describe(error)
}

pub fn level_for_slot(slot: Int) -> String {
  case int.modulo(slot, 6) {
    Ok(0) -> "TRACE"
    Ok(1) -> "DEBUG"
    Ok(2) -> "INFO"
    Ok(3) -> "WARN"
    Ok(4) -> "ERROR"
    _ -> "FATAL"
  }
}

pub fn migrate(connection: Connection) -> Result(Nil, String) {
  result.map(
    sqlite_actor.migrate(connection, [
      #(1, schema_sql()),
      #(
        2,
        "ALTER TABLE jobs ADD COLUMN next_attempt_at INTEGER NOT NULL DEFAULT 0",
      ),
    ]),
    fn(_) { Nil },
  )
}

fn schema_sql() -> String {
  "CREATE TABLE IF NOT EXISTS beats (
     slot INTEGER PRIMARY KEY,
     at TEXT NOT NULL,
     level TEXT NOT NULL
   );
   CREATE TABLE IF NOT EXISTS jobs (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     slot INTEGER NOT NULL UNIQUE,
     path TEXT NOT NULL,
     body TEXT NOT NULL,
     status TEXT NOT NULL DEFAULT 'pending',
     attempts INTEGER NOT NULL DEFAULT 0,
     created_at TEXT NOT NULL
   );"
}

/// Record the beat for `slot` and enqueue its job if the slot has not been seen, in 1 transaction. Returns whether the job was created.
pub fn enqueue_beat(
  connection: Connection,
  slot: Int,
  at: String,
) -> Result(Bool, String) {
  let body = json.object([#("slot", json.int(slot))]) |> json.to_string
  let outcome =
    glite.transaction(connection, glite.Immediate, fn(tx) {
      use changed <- result.try(result.map_error(
        tx.exec(
          tx,
          "INSERT OR IGNORE INTO beats (slot, at, level) VALUES (?, ?, ?)",
          [
            glite.int(slot),
            glite.text(at),
            glite.text(level_for_slot(slot)),
          ],
        ),
        db_error,
      ))
      use _ <- result.try(result.map_error(
        tx.exec(
          tx,
          "INSERT OR IGNORE INTO jobs (slot, path, body, created_at) VALUES (?, '/jobs/beat', ?, ?)",
          [
            glite.int(slot),
            glite.text(body),
            glite.text(at),
          ],
        ),
        db_error,
      ))
      Ok(changed == 1)
    })
  case outcome {
    Ok(created) -> Ok(created)
    Error(RolledBack(message)) -> Error(message)
    Error(Database(error)) -> Error(db_error(error))
  }
}

/// Mark the job for `slot` delivered. The endpoint that receives the job calls this, and receiving it again changes nothing.
pub fn complete_job(connection: Connection, slot: Int) -> Result(Nil, String) {
  case
    glite.exec(connection, "UPDATE jobs SET status = 'done' WHERE slot = ?", [
      glite.int(slot),
    ])
  {
    Ok(_) -> Ok(Nil)
    Error(error) -> Error(db_error(error))
  }
}

/// The slots of the pending jobs that are due at `now`, in Unix seconds, oldest first.
pub fn due_jobs(connection: Connection, now: Int) -> Result(List(Int), String) {
  let slot_decoder = {
    use slot <- row.element(0, row.int)
    row.success(slot)
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT slot FROM jobs WHERE status = 'pending' AND next_attempt_at <= ? ORDER BY next_attempt_at, slot LIMIT ?",
      [glite.int(now), glite.int(jobs_per_tick)],
      slot_decoder,
    ),
    db_error,
  )
}

/// Count 1 delivery attempt. A job that is still pending waits twice as long after each attempt, and is marked dead after the last one.
fn record_attempt(
  connection: Connection,
  slot: Int,
  now: Int,
) -> Result(Nil, String) {
  case
    glite.exec(
      connection,
      "UPDATE jobs SET attempts = attempts + 1, status = CASE WHEN status = 'pending' AND attempts + 1 >= ? THEN 'dead' ELSE status END, next_attempt_at = ? + (? << attempts) WHERE slot = ?",
      [
        glite.int(max_attempts),
        glite.int(now),
        glite.int(slot_seconds),
        glite.int(slot),
      ],
    )
  {
    Ok(_) -> Ok(Nil)
    Error(error) -> Error(db_error(error))
  }
}

/// Deliver every due job and count the attempt. `deliver` sends the job to the endpoint, which marks it done, so a job that stays pending is tried again. A crash before the attempt is counted repeats the delivery, so the endpoint must accept a job twice.
pub fn run_due_jobs(
  connection: Connection,
  now: Int,
  deliver: fn(Int) -> Nil,
) -> Result(Nil, String) {
  use slots <- result.try(due_jobs(connection, now))
  list.try_each(slots, fn(slot) {
    deliver(slot)
    record_attempt(connection, slot, now)
  })
}

pub fn list_beats(connection: Connection) -> Result(List(Beat), String) {
  let beat_decoder = {
    use slot <- row.element(0, row.int)
    use at <- row.element(1, row.text)
    use level <- row.element(2, row.text)
    row.success(Beat(slot:, at:, level:))
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT slot, at, level FROM beats ORDER BY slot DESC LIMIT 10",
      [],
      beat_decoder,
    ),
    db_error,
  )
}

pub fn list_jobs(connection: Connection) -> Result(List(Job), String) {
  let job_decoder = {
    use id <- row.element(0, row.int)
    use slot <- row.element(1, row.int)
    use status <- row.element(2, row.text)
    use attempts <- row.element(3, row.int)
    row.success(Job(id:, slot:, status:, attempts:))
  }
  result.map_error(
    glite.query(
      connection,
      "SELECT id, slot, status, attempts FROM jobs ORDER BY id DESC LIMIT 10",
      [],
      job_decoder,
    ),
    db_error,
  )
}

pub fn job_counts(connection: Connection) -> Result(#(Int, Int), String) {
  let count_decoder = {
    use pending <- row.element(0, row.int)
    use done <- row.element(1, row.int)
    row.success(#(pending, done))
  }
  result.map_error(
    glite.query_one(
      connection,
      "SELECT coalesce(sum(status = 'pending'), 0), coalesce(sum(status = 'done'), 0) FROM jobs",
      [],
      count_decoder,
    ),
    db_error,
  )
}

fn now_slot_and_at() -> #(Int, String) {
  let slot = case int.divide(ssr_shell.unix_seconds(), slot_seconds) {
    Ok(value) -> value
    Error(_) -> 0
  }
  #(slot, ssr_shell.now_rfc3339())
}

fn deliver_job(slot: Int) -> Nil {
  let body = json.object([#("slot", json.int(slot))]) |> json.to_string
  // The bracketed IPv6 loopback, because Mist binds IPv6 loopback here while httpc defaults to IPv4.
  let url = "http://[::1]:" <> int.to_string(port) <> "/jobs/beat"
  case http_client.post_json(url, body) {
    Ok(http_client.Response(status: 204, ..)) -> Nil
    Ok(http_client.Response(status:, ..)) ->
      io.println("ticker job beat failed with status " <> int.to_string(status))
    Error(message) -> io.println("ticker job beat failed: " <> message)
  }
  Nil
}

fn tick_loop(connection: Connection) -> Nil {
  process.sleep(slot_seconds * 1000)
  let #(slot, at) = now_slot_and_at()
  case enqueue_beat(connection, slot, at) {
    Ok(_) -> Nil
    Error(message) -> io.println("ticker enqueue failed: " <> message)
  }
  case run_due_jobs(connection, ssr_shell.unix_seconds(), deliver_job) {
    Ok(_) -> Nil
    Error(message) -> io.println("ticker delivery failed: " <> message)
  }
  tick_loop(connection)
}

fn view_page(
  beats: List(Beat),
  jobs: List(Job),
  counts: #(Int, Int),
) -> String {
  let beat_rows =
    list.map(beats, fn(beat) {
      html.li([], [
        html.text(
          int.to_string(beat.slot) <> " " <> beat.level <> " " <> beat.at,
        ),
      ])
    })
  let job_rows =
    list.map(jobs, fn(job) {
      html.li([], [
        html.text(
          "job "
          <> int.to_string(job.id)
          <> " slot "
          <> int.to_string(job.slot)
          <> " "
          <> job.status
          <> " attempts "
          <> int.to_string(job.attempts),
        ),
      ])
    })
  let view =
    html.div([attribute.class("ticker")], [
      html.h1([], [html.text("ticker")]),
      html.p([], [
        html.text(
          int.to_string(counts.0)
          <> " pending, "
          <> int.to_string(counts.1)
          <> " done",
        ),
      ]),
      html.h2([], [html.text("beats")]),
      html.ul([], beat_rows),
      html.h2([], [html.text("jobs")]),
      html.ul([], job_rows),
    ])
  ssr_shell.page_shell_with_head("ticker", "", "", json.object([]), view, [
    html.meta([
      attribute.http_equiv("refresh"),
      attribute.content(int.to_string(slot_seconds)),
    ]),
  ])
}

fn handle_index(connection: Connection) {
  case list_beats(connection), list_jobs(connection), job_counts(connection) {
    Ok(beats), Ok(jobs), Ok(counts) ->
      ssr_shell.string_response(200, view_page(beats, jobs, counts), [
        #("Content-Type", "text/html; charset=utf-8"),
      ])
    Error(message), _, _ -> ssr_shell.string_response(500, message, [])
    _, Error(message), _ -> ssr_shell.string_response(500, message, [])
    _, _, Error(message) -> ssr_shell.string_response(500, message, [])
  }
}

fn routes(connection: Connection) -> List(ssr_shell.Route(MistConnection)) {
  [
    ssr_shell.route("GET", "/", fn(_, _) { handle_index(connection) }),
    ssr_shell.route("POST", "/tick", fn(_, _) {
      let #(slot, at) = now_slot_and_at()
      case enqueue_beat(connection, slot, at) {
        Ok(_) -> ssr_shell.string_response(204, "", [])
        Error(message) -> ssr_shell.string_response(500, message, [])
      }
    }),
    ssr_shell.route("POST", "/jobs/beat", fn(req, _) {
      handle_job_beat(connection, req)
    }),
  ]
}

fn handler(connection: Connection, req: Request(MistConnection)) {
  ssr_shell.dispatch(routes(connection), req, fn(_) {
    ssr_shell.string_response(404, "Not found", [])
  })
}

fn handle_job_beat(connection: Connection, req: Request(MistConnection)) {
  case ssr_shell.read_text_body(req, 1024) {
    Error(ssr_shell.BodyTooLarge) | Error(ssr_shell.BodyUnreadable) ->
      ssr_shell.string_response(400, "Failed to read request body", [])
    Error(ssr_shell.BodyNotUtf8) ->
      ssr_shell.string_response(400, "Request body is not valid UTF-8", [])
    Ok(body) -> {
      let slot_decoder = {
        use slot <- decode.field("slot", decode.int)
        decode.success(slot)
      }
      case json.parse(body, slot_decoder) {
        Error(_) -> ssr_shell.string_response(400, "Failed to decode beat", [])
        Ok(slot) ->
          case complete_job(connection, slot) {
            Ok(_) -> {
              io.println("ticker job beat " <> int.to_string(slot))
              ssr_shell.string_response(204, "", [])
            }
            Error(message) -> ssr_shell.string_response(500, message, [])
          }
      }
    }
  }
}

pub fn main() {
  io.println("Hello from ticker!")
  let assert Ok(connection) = sqlite_actor.connect_file("data/ticker.db")
  let assert Ok(_) = migrate(connection)
  // Unlinked, so a delivery failure in the loop cannot take the server down with it.
  let _pid = process.spawn_unlinked(fn() { tick_loop(connection) })
  ssr_shell.serve(port, fn(req) { handler(connection, req) })
}
