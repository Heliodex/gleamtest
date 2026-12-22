import gleeunit
import gleeunit/should
import glite
import glite/config
import ticker

pub fn main() -> Nil {
  gleeunit.main()
}

pub fn level_rotates_by_slot_test() {
  ticker.level_for_slot(0) |> should.equal("TRACE")
  ticker.level_for_slot(2) |> should.equal("INFO")
  ticker.level_for_slot(5) |> should.equal("FATAL")
  ticker.level_for_slot(6) |> should.equal("TRACE")
}

pub fn enqueue_is_idempotent_and_completion_counts_test() {
  let assert Ok(connection) = glite.connect(config.memory())
  let assert Ok(_) = ticker.migrate(connection)

  ticker.enqueue_beat(connection, 10, "2026-01-01T00:00:00Z")
  |> should.equal(Ok(True))
  // The same slot again creates nothing.
  ticker.enqueue_beat(connection, 10, "2026-01-01T00:00:00Z")
  |> should.equal(Ok(False))

  ticker.list_beats(connection)
  |> should.equal(
    Ok([ticker.Beat(slot: 10, at: "2026-01-01T00:00:00Z", level: "ERROR")]),
  )

  ticker.job_counts(connection) |> should.equal(Ok(#(1, 0)))
  let assert Ok(_) = ticker.complete_job(connection, 10)
  ticker.job_counts(connection) |> should.equal(Ok(#(0, 1)))
  ticker.list_jobs(connection)
  |> should.equal(
    Ok([ticker.Job(id: 1, slot: 10, status: "done", attempts: 0)]),
  )

  let assert Ok(_) = glite.disconnect(connection)
}

fn database_with_job() -> glite.Connection {
  let assert Ok(connection) = glite.connect(config.memory())
  let assert Ok(_) = ticker.migrate(connection)
  let assert Ok(_) = ticker.enqueue_beat(connection, 10, "2026-01-01T00:00:00Z")
  connection
}

fn job(connection: glite.Connection) -> #(String, Int) {
  let assert Ok([job]) = ticker.list_jobs(connection)
  #(job.status, job.attempts)
}

pub fn a_failed_job_is_retried_with_backoff_then_given_up_on_test() {
  let connection = database_with_job()
  let fail = fn(_) { Nil }

  let assert Ok(_) = ticker.run_due_jobs(connection, 100, fail)
  job(connection) |> should.equal(#("pending", 1))
  // Not due again until 2 seconds later, and then 4 seconds after that.
  ticker.due_jobs(connection, 101) |> should.equal(Ok([]))
  ticker.due_jobs(connection, 102) |> should.equal(Ok([10]))
  let assert Ok(_) = ticker.run_due_jobs(connection, 102, fail)
  ticker.due_jobs(connection, 105) |> should.equal(Ok([]))
  let assert Ok(_) = ticker.run_due_jobs(connection, 106, fail)

  job(connection) |> should.equal(#("dead", 3))
  ticker.due_jobs(connection, 1_000_000) |> should.equal(Ok([]))
}

pub fn a_delivered_job_is_not_sent_again_test() {
  let connection = database_with_job()
  let assert Ok(_) =
    ticker.run_due_jobs(connection, 100, fn(slot) {
      let assert Ok(_) = ticker.complete_job(connection, slot)
      Nil
    })
  job(connection) |> should.equal(#("done", 1))
  ticker.due_jobs(connection, 1_000_000) |> should.equal(Ok([]))
}
