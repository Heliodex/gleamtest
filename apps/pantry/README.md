# Pantry

The Gleam counterpart of the wt pantry example: a small shared pantry inventory as a server-only Gleam app. There is no client package and no client build. Each interaction posts a normal HTML form, and a small inline script swaps the returned fragment into `#pantry` when JavaScript is available.

## Run

```bash
cd apps/pantry && gleam run
```

The server listens on http://localhost:4104. Items are stored in `data/pantry.db`, relative to the package directory, and the `data` directory is created at startup if needed. A fresh database is seeded with 6 items; the seed only runs while the table is empty, so a restart never duplicates it.

## Routes

| Route | Purpose |
| --- | --- |
| `GET /` | Full page |
| `GET /items` | Pantry fragment for search and filter requests |
| `POST /items` | Add an item |
| `POST /items/{id}/adjust` | Increment or decrement one item |
| `POST /items/{id}/delete` | Remove an item |

Search takes `?q=` (a case-insensitive name match) and `?filter=low` (low stock only; low means quantity at or below the threshold). Items are grouped by shelf in the view, with low-stock items marked.

A form post carrying an `HX-Request` header is answered with the fragment only; without that header it is answered with the full page, so the forms work with and without JavaScript.

```bash
# Full page.
curl http://localhost:4104/

# Fragment only, as the inline script requests it while typing.
curl -H "HX-Request: true" "http://localhost:4104/items?q=milk"

# Add an item (fragment back, because of the header).
curl -X POST -H "HX-Request: true" --data "name=Coffee&shelf=Dry goods&quantity=2&threshold=1" http://localhost:4104/items

# Step an item down (clamped at 0) and remove another.
curl -X POST -H "HX-Request: true" --data "delta=-1&q=&filter=all" http://localhost:4104/items/1/adjust
curl -X POST -H "HX-Request: true" --data "q=&filter=all" http://localhost:4104/items/1/delete
```

## Differences from the wt original

- An inline fetch script replaces the vendored HTMX: it intercepts submits, sends the `HX-Request` header and swaps `#pantry`'s inner HTML. There is no `htmx.min.js`, no `hx-*` attributes and no debounced `hx-trigger`; the search input debounces by hand instead.
- Without the header a post is answered with the full page and status 200, rather than the wt original's 303 redirect after an add. Validation failures are shown as a notice in the returned HTML rather than marked with an `X-Pantry-Error` header, so the inline script resets the add form either way.
- Routing is manual path matching: `req.path` is split on `/` and the segments matched by hand, rather than Go mux patterns like `POST /items/{id}/adjust`.
- Ids are integers from SQLite (`INTEGER PRIMARY KEY AUTOINCREMENT`), rather than the random string ids the wt original generates. Consequently there is no `unit` column and no per-item updated-at time with relative rendering; a shelf is free text (blank falls back to "Other") rather than 1 of 4 fixed categories.
- The database is a local SQLite file opened through glite, whose connection is captured directly by the handlers (glite serialises shared connections, so no actor is needed), rather than the supervisor storage service the wt original talks to.
- A fresh pantry here is seeded with 6 items; the wt original starts empty.
