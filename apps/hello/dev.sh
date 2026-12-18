#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")"
exec ../../scripts/dev_app.sh . 4101
