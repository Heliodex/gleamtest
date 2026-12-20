# App templates

- `server-only/` is a single Gleam package using `ssr_shell`: copy it with `scripts/new_app.sh <name> <port>`, which writes the app into `apps/<name>/` and generates a `dev.sh` wired to the shared watched runner in `scripts/dev_app.sh`. The template holds the `__APP_NAME__` and `__PORT__` placeholders, so `gleam build` inside `templates/server-only/` fails by design; build the app that `new_app.sh` writes instead.
- For a full-stack app with a browser client, copy the three-package layout of `apps/todo/` (`shared/`, `client/`, `server/`) instead, and depend on the `remote`, `remote_client`, `remote_server`, `springs`, and `timers` packages in `packages/` by relative path. The todo `dev.sh` shows the watched three-package runner.
- Dependency constraints are kept identical across sibling packages and checked by `scripts/check_versions.py`.
