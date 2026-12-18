#!/usr/bin/env bash
# Run a server-only app with watched restarts, shared by the example apps.
# Usage: dev_app.sh <app-dir> <port>
set -uo pipefail

APP_DIR=${1:?usage: dev_app.sh <app-dir> <port>}
PORT=${2:?usage: dev_app.sh <app-dir> <port>}

cd "$APP_DIR"

# Snapshot a tree as "path size mtime" lines, hashed, for change detection.
snapshot() {
	find "$@" -type f -print0 2>/dev/null | sort -z | xargs -0 stat -c '%n %s %y' 2>/dev/null | md5sum | cut -d' ' -f1
}

SERVER_PID=""
SERVER_PID_FILE=$(mktemp)

start_server() {
	echo "[dev] starting $APP_DIR on http://localhost:$PORT"
	# setsid gives the server its own process group (gleam + the beam it spawns), so stop_server can kill both with one signal.
	# setsid forks when it is launched as a background job leader, so $! can be a short-lived parent rather than the session leader.
	# The session leader therefore records its own pid, and stop_server signals that process group.
	: >"$SERVER_PID_FILE"
	setsid bash -c 'echo $$ >"$1"; exec gleam run' _ "$SERVER_PID_FILE" &
	SERVER_PID=$!
	for _ in $(seq 1 50); do
		if [ -s "$SERVER_PID_FILE" ]; then
			SERVER_PID=$(cat "$SERVER_PID_FILE")
			break
		fi
		sleep 0.1
	done
}

stop_server() {
	if [ -n "$SERVER_PID" ]; then
		kill -TERM -- "-$SERVER_PID" 2>/dev/null
		wait "$SERVER_PID" 2>/dev/null
		SERVER_PID=""
	fi
}

trap 'stop_server; rm -f "$SERVER_PID_FILE"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

start_server
src_hash=$(snapshot src)

while kill -0 "$SERVER_PID" 2>/dev/null; do
	sleep 0.5
	new_src_hash=$(snapshot src)
	if [ "$new_src_hash" != "$src_hash" ]; then
		src_hash="$new_src_hash"
		echo "[dev] src/ changed"
		stop_server
		start_server
	fi
done

echo "[dev] server exited" >&2
exit 1
