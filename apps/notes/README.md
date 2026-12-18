# notes

The Gleam counterpart of the wt notes example: a server-only app that stores short text notes in SQLite and serves them as JSON. It has no shared or client package, because there is nothing to share and no page to hydrate. Only the newest 50 notes are kept.

## Run

```bash
cd apps/notes && gleam run
```

The server listens on http://localhost:4102. Notes are stored in `data/notes.db`, relative to the package directory (so, relative to the working directory when the server is run as above), and the `data` directory is created at startup if needed.

```bash
# Instructions, as plain text.
curl http://localhost:4102/

# All stored notes, oldest first, as a JSON array.
curl http://localhost:4102/notes

# Store a note (the request body is the note text) and answer with the created note.
curl -X POST --data-binary "hello" http://localhost:4102/notes
```

An empty or whitespace-only note is answered with `400`, and a note whose body is longer than 2048 bytes is answered with `400` too. A created note is answered with `201`, and anything else is answered with `404`.

## Differences from the wt original

- Note ids are integers from SQLite (`INTEGER PRIMARY KEY AUTOINCREMENT`, served as JSON numbers), rather than the random string ids the wt original generates.
- An overlong body is rejected with `400`, rather than being silently truncated to 2048 bytes by the wt original's limited reader.
- The notes live in an in-process SQLite file opened through glite, whose connection is shared between the request handlers, rather than in the supervisor storage service the wt original talks to.
- The timestamp field is named `created_at`, rather than `createdAt`, and holds an RFC 3339 UTC string.
