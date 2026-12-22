#!/usr/bin/env bash
# Run every check in the repository, without changing any source file:
#
#   ./scripts/test.sh
set -euo pipefail

cd "$(dirname "$0")/.."

# The templates hold placeholders, so they are not valid Gleam until new_app.sh fills them in.
git ls-files -z '*.gleam' ':!templates' | xargs -0 gleam format --check
python3 apps/todo/scripts/check_comments.py
python3 scripts/check_versions.py

# A fresh checkout resolves every package that has path dependencies against the Hex API, which refuses requests once its rate limit is reached, so that alone is waited out and retried.
fetch_deps() {
	local output
	for _ in 1 2 3 4 5; do
		if output=$(gleam deps download 2>&1); then return; fi
		grep -q "rate limit" <<<"$output" || break
		echo "Hex rate limit reached, retrying in 60 s"
		sleep 60
	done
	echo "$output"
	return 1
}

# Every app and package that has tests
for toml in apps/*/gleam.toml apps/todo/*/gleam.toml packages/*/gleam.toml; do
	dir=$(dirname "$toml")
	[ -d "$dir/test" ] || continue
	echo "== $dir"
	(cd "$dir" && fetch_deps && gleam test)
done

# Shared code runs on both sides, but its tests default to JavaScript only
echo "== apps/todo/shared (erlang)"
(cd apps/todo/shared && gleam test --target erlang)
