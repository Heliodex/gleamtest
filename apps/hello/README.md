# hello

The Gleam counterpart of the wt hello example: a server-only app that answers every request with its method and path as plain text. It has no shared or client package, because there is nothing to share and no page to hydrate. The `?spin=1` query intentionally never answers, for timeout tests.

## Run

```bash
cd apps/hello && gleam run
```

The server listens on http://localhost:4101. Requests can be made with `curl http://localhost:4101/some/path`, and the response body names the method and path.
