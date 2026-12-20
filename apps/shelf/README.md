# shelf

The Gleam counterpart of the wt shelf example: a server-only app that shelves links with tags, searches them, and records a click every time a link is visited through `/go/{id}`. Links, tags, and clicks live in SQLite at `data/shelf.db`, and a fresh database is seeded with 4 demo links.

## Run

```sh
scripts/build_fragment_client.sh
gleam run
```

Run the build script first (from the repository root), and rebuild after changing **packages/fragment_client**. Without the build the shelf still serves and every form works, it just submits natively with a full page instead of swapping the `#shelf` fragment.

The server listens on <http://localhost:4105>. Set no environment variables; the database path and port are fixed in the source.

## Routes

- `GET /` – the shelf: a searchable, paginated list (12 links per page) with tag counts, an add-a-link form, and search via `?q=`, `?tag=`, and `?page=`.
- `POST /links` – add a link from the `url`, `title`, `description`, and comma-separated `tags` form fields, then redirect to `/?added=1`. An empty title falls back to the URL host.
- `GET /links/{id}` – the detail page for 1 link: its tags, click count, last 14 days of per-day counts, and its 30 most recent clicks.
- `POST /links/{id}/delete` – delete a link (with its tags and clicks), then redirect to `/?deleted=1`.
- `GET /go/{id}` – record a click, then redirect (302) to the link URL verbatim. Unknown ids answer 404.

## Differences from wt

- Routing is manual: `req.path` is split on `/` and matched by hand, because there is no router, and the query string is parsed with `gleam/uri` from the `Option(String)` in `gleam_http` 4.5.
- Redirects are built by hand with `ssr_shell.string_response(302, ...)` and a `Location` header, because `ssr_shell` has no redirect helper.
- There is no templates directory: the views are Lustre elements rendered on the server, with a small block of inline CSS in the page head instead of the wt stylesheet.
- Link ids are SQLite `AUTOINCREMENT` integers rather than wt text ids, and list filtering uses `instr(lower(...), lower(?))` with the search text bound as a parameter, as wt does.
- Tag validation is lighter than wt: tags are normalised (trimmed, lowercased, a leading `#` stripped, empties dropped, duplicates removed) but not restricted to the wt character set.
- The seed uses 4 fixed demo links with fixed past click timestamps, and `seed/1` is a no-op when the links table is non-empty.
