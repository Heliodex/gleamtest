#!/usr/bin/env bash
# Run the whole experiment with one command:
#
#   ./dev.sh
#
# Builds the client, starts the server (http://localhost:4000), then
# watches client/src and shared/src: client changes rebuild the client
# JS the server hands out, shared changes also restart the server.
# Refresh the browser after a rebuild. Changes to server/src need a
# restart (Ctrl-C and run again).
set -uo pipefail

cd "$(dirname "$0")"

build_client() {
  echo "[dev] building client..."
  (cd client && gleam build)
}

# Snapshot a tree as "path size mtime" lines, hashed, for change detection.
snapshot() {
  find "$@" -type f -print0 2>/dev/null | sort -z | xargs -0 stat -c '%n %s %y' 2>/dev/null | md5sum | cut -d' ' -f1
}

SERVER_PID=""

start_server() {
  echo "[dev] starting server on http://localhost:4000"
  # setsid gives the server its own process group (gleam + the beam it
  # spawns), so stop_server can kill both with one signal.
  setsid bash -c 'cd server && exec gleam run' &
  SERVER_PID=$!
}

stop_server() {
  if [ -n "$SERVER_PID" ]; then
    kill -TERM -- "-$SERVER_PID" 2>/dev/null
    wait "$SERVER_PID" 2>/dev/null
    SERVER_PID=""
  fi
}

trap 'stop_server' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

build_client || { echo "[dev] initial client build failed" >&2; exit 1; }
start_server

client_hash=$(snapshot client/src)
shared_hash=$(snapshot shared/src)

while kill -0 "$SERVER_PID" 2>/dev/null; do
  sleep 0.5

  new_shared_hash=$(snapshot shared/src)
  if [ "$new_shared_hash" != "$shared_hash" ]; then
    shared_hash="$new_shared_hash"
    echo "[dev] shared/ changed"
    if build_client; then
      stop_server
      start_server
    fi
    continue
  fi

  new_client_hash=$(snapshot client/src)
  if [ "$new_client_hash" != "$client_hash" ]; then
    client_hash="$new_client_hash"
    build_client || echo "[dev] client build failed (see above); waiting for next change"
  fi
done

echo "[dev] server exited" >&2
exit 1
