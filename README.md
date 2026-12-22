# Gleam Tasks

Gleam Tasks is a project-based task board built with Gleam, Lustre, Mist, and SQLite. The page is rendered on the server, hydrated in the browser, and fully usable without JavaScript. Tasks belong to projects, and each task carries notes, a priority, and an optional due date. Data is persisted in a local SQLite database.

## Prerequisites

- Gleam 1.19.2 and Erlang/OTP 29 were used for development, and Gleam 1.11 or newer is required by the locked dependencies.
- A C toolchain (`gcc`, `make`, and `rebar3`) is required for the first build, because the SQLite NIF is compiled from bundled C source. The first build took 18.81 seconds on the development machine, and later builds reuse the compiled NIF.
- The `sqlite3` command-line program is optional, and is useful for inspecting the database file directly.

## Run

```bash
./apps/todo/dev.sh
```

The script builds the client, starts the server at http://localhost:4000, and then watches **apps/todo/client/src**, **apps/todo/shared/src**, and **apps/todo/server/src**. Client changes rebuild the browser code, and shared and server changes restart the server. The browser should be refreshed after a rebuild.

## Production build

```bash
./apps/todo/prod.sh
```

This builds a minified bundle of the client with `lustre_dev_tools`, then starts the server with `CLIENT_BUNDLE=1` so that the page loads it. The build needs `bun` on the PATH, and has been tested with Bun 1.5.0. The development script serves the unbundled modules, as before.

## Layout

Apps live under **apps/**, with 1 directory per package inside each app. The main app is **apps/todo/**. Smaller example apps built to probe the stack against the wt examples live alongside it: **apps/hello/**, **apps/notes/**, **apps/ticker/**, **apps/shelf/**, and **apps/pantry/**, each with its own README.

- **apps/todo/shared/** contains the model, the view, the wire codecs, the spring animation code, and the pure reorder and filtering logic. It is compiled for both targets, so it must not contain target-specific code.
- **apps/todo/client/** contains the browser update loop and the stylesheet in **apps/todo/client/static/styles.css**.
- **apps/todo/server/** contains the Mist server, the RPC dispatch, and the SQLite store in **apps/todo/server/src/todo_store.gleam**.
- **apps/todo/server/data/todos.db** is the runtime database. It is created on first run and is not committed.
- **apps/todo/scripts/** contains the development tooling, including the comment checker.
- **packages/** contains helper packages shared by apps: `remote` (typed remote functions and codecs), `remote_client` (fetch invocation), `remote_server` (Mist dispatch), `springs` (the damped spring), `ssr_shell` (routing, the server-rendered page shell, static serving, form outcomes, and date/JSON helpers), `fragment_client` (the typed fragment-swap client for server-rendered apps, built by **scripts/build_fragment_client.sh**), `sqlite_actor` (single-owner glite actor and migration runner), `http_client` (Erlang HTTP client over OTP `httpc`), `timers` (browser intervals and a polling effect), and `listkit` with `listkit_client` (animated list motion, drag maths, measurement, and the frame loop).

## Test

```bash
./scripts/test.sh
```

This checks formatting, comments, and dependency constraints, then runs the tests of every app and package that has them. The shared tests are run on both JavaScript and Erlang. GitHub Actions runs the same script on every push and pull request.

The shared tests cover the codecs, the model round trip, the rendered view, the filtering, and the reorder helpers. The server tests cover CRUD, restart persistence, the version 1 to version 2 migration, projects, editing, and per-project moves.

## Local workarounds

- Dragging is tracked by handlers on the app root, because Plinth exposes no pointer coordinate bindings. Tracking pauses while the pointer is outside the app column, and a move with no button held ends the drag when the pointer returns.
- The version 1 to version 2 migration rebuilds the todos table, because SQLite refuses a REFERENCES column with a non-null default while foreign keys are on.
- Lookup conditions in guards are written as nested case expressions, because Gleam guards cannot call functions.
- A record type and constructor that are both used are imported in both forms, for example `type Todo` alongside `Todo`.
- The `gleam_time` dependency in **apps/todo/shared/gleam.toml** is pinned below 1.12, because version 1.12 requires Gleam stdlib 1.3 while client and server lock stdlib 1.0.3. The client lock entry for `gleam_time` was added by hand, because a full `gleam update` also updates unrelated dependencies.

## Notes

- Requests that could change state are refused with status 403 when a browser made them from another origin (`ssr_shell.same_origin`).
- Every mutation returns the whole board, so the client replaces its model instead of reconciling deltas.
- Changes are pushed to every open page as server-sent events from **/events**. Each board carries a revision, so an older board never replaces a newer one.
- Dragging is available for a single selected project in manual order with no search term or status filter applied. Up and down buttons are shown otherwise, and the same buttons are the no-JavaScript path.
- Issues encountered with the stack are recorded in **ISSUES.md**.
