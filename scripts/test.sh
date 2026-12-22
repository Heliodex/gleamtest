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

# Every app and package that has tests
for toml in apps/*/gleam.toml apps/todo/*/gleam.toml packages/*/gleam.toml; do
	dir=$(dirname "$toml")
	[ -d "$dir/test" ] || continue
	echo "== $dir"
	(cd "$dir" && gleam test)
done

# Shared code runs on both sides, but its tests default to JavaScript only
echo "== apps/todo/shared (erlang)"
(cd apps/todo/shared && gleam test --target erlang)
