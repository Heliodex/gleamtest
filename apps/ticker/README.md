# ticker

The Gleam counterpart of the wt ticker example. A spawned process records a beat every 2 seconds (10 seconds in the wt original, shortened here so the behaviour is visible without waiting) and enqueues a durable job for it, which is then delivered in-process. The index page lists recent beats and jobs, refreshing itself every 2 seconds.

The wt supervisor provides the schedule and the job queue. Here a spawned Erlang process provides the schedule, and SQLite tables provide the queue. Delivery is in-process because `gleam_fetch` is JavaScript-only, so the Erlang server has no HTTP client for a loopback self-call; the `/jobs/beat` endpoint remains available for external delivery.

## Run

```bash
cd apps/ticker && gleam run
```

The server listens on http://localhost:4103. `POST /tick` records the current beat on demand, for testing without waiting for the schedule.
