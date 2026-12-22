# ticker

The Gleam counterpart of the wt ticker example. A spawned process records a beat every 2 seconds (10 seconds in the wt original, shortened here so the behaviour is visible without waiting) and enqueues a durable job for it, which is then delivered by calling this app's own `/jobs/beat` endpoint over loopback HTTP. A job is delivered up to 3 times, with the wait doubling between attempts, and is then marked as dead. The index page lists recent beats and jobs, refreshing itself every 2 seconds.

The wt supervisor provides the schedule and the job queue. Here a spawned Erlang process provides the schedule, SQLite tables provide the queue, and the `http_client` package (OTP `httpc` over FFI, because `gleam_fetch` is JavaScript-only) provides the loopback delivery call.

## Run

```bash
cd apps/ticker && gleam run
```

The server listens on http://localhost:4103. `POST /tick` records the current beat on demand, for testing without waiting for the schedule.
