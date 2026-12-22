#!/usr/bin/env bash
# Build the minified client bundle, then run the server with it:
#
#   ./apps/todo/prod.sh
set -euo pipefail

cd "$(dirname "$0")"

(cd client && gleam run -m lustre/dev build)
cd server
CLIENT_BUNDLE=1 exec gleam run
