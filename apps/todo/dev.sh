#!/usr/bin/env bash
# Run the whole experiment with one command:
#
#   ./apps/todo/dev.sh
#
# Builds the client, and starts the server (http://localhost:4000).
# Watches client/src, shared/src, and server/src.
# Client changes rebuild the client JS the server hands out.
# Shared and server changes restart the server.
# Refresh the browser after a rebuild.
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
SERVER_PID_FILE=$(mktemp)

start_server() {
	echo "[dev] starting server on http://localhost:4000"
	# setsid gives the server its own process group (gleam + the beam it spawns), so stop_server can kill both with one signal.
	# setsid forks when it is launched as a background job leader, so $! can be a short-lived parent rather than the session leader.
	# The session leader therefore records its own pid, and stop_server signals that process group.
	: >"$SERVER_PID_FILE"
	setsid bash -c 'echo $$ >"$1"; cd server && exec gleam run' _ "$SERVER_PID_FILE" &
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

build_client || {
	echo "[dev] initial client build failed" >&2
	exit 1
}
start_server

client_hash=$(snapshot client/src)
shared_hash=$(snapshot shared/src)
server_hash=$(snapshot server/src)

while kill -0 "$SERVER_PID" 2>/dev/null; do
	sleep 0.5

	new_server_hash=$(snapshot server/src)
	if [ "$new_server_hash" != "$server_hash" ]; then
		server_hash="$new_server_hash"
		echo "[dev] server/ changed"
		stop_server
		start_server
		continue
	fi

	new_shared_hash=$(snapshot shared/src)
	if [ "$new_shared_hash" != "$shared_hash" ]; then
		shared_hash="$new_shared_hash"
		echo "[dev] shared/ changed"
		if build_client; then
			stop_server
			start_server
			server_hash=$(snapshot server/src)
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
