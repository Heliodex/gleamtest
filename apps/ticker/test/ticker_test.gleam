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
    Ok([ticker.Job(id: 1, slot: 10, status: "done", attempts: 1)]),
  )

  let assert Ok(_) = glite.disconnect(connection)
}
