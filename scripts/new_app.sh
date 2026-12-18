#!/usr/bin/env bash
# Scaffold a server-only app from templates/server-only into apps/<name>.
# Usage: new_app.sh <name> <port>
set -euo pipefail

NAME=${1:?usage: new_app.sh <name> <port>}
PORT=${2:?usage: new_app.sh <name> <port>}

case "$NAME" in
*[!a-z0-9_]* | [0-9_]*)
	echo "new_app: name must start with a letter and contain only lowercase letters, numbers, and underscores" >&2
	exit 1
	;;
esac
case "$PORT" in
*[!0-9]*) echo "new_app: port must be a number" >&2; exit 1 ;;
esac
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DEST="$ROOT/apps/$NAME"

if [ -e "$DEST" ]; then
	echo "new_app: $DEST already exists" >&2
	exit 1
fi

mkdir -p "$DEST/src" "$DEST/test"
sed -e "s/__APP_NAME__/$NAME/g" -e "s/__PORT__/$PORT/g" "$ROOT/templates/server-only/gleam.toml" >"$DEST/gleam.toml"
sed -e "s/__APP_NAME__/$NAME/g" -e "s/__PORT__/$PORT/g" "$ROOT/templates/server-only/src/main.gleam" >"$DEST/src/$NAME.gleam"
sed -e "s/__APP_NAME__/$NAME/g" -e "s/__PORT__/$PORT/g" "$ROOT/templates/server-only/test/app_test.gleam" >"$DEST/test/${NAME}_test.gleam"
sed -e "s/__APP_NAME__/$NAME/g" -e "s/__PORT__/$PORT/g" "$ROOT/templates/server-only/README.md" >"$DEST/README.md"
printf '#!/usr/bin/env bash\nset -uo pipefail\ncd "$(dirname "$0")"\nexec ../../scripts/dev_app.sh . %s\n' "$PORT" >"$DEST/dev.sh"
chmod +x "$DEST/dev.sh"

echo "Created $DEST on port $PORT"
echo "Run it with: cd apps/$NAME && gleam run"
