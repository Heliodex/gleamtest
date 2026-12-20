#!/usr/bin/env bash
# Build the typed fragment client that server-rendered apps (pantry, shelf)
# swap fragments with. Run once before starting either app; without the
# built modules the apps still serve, and their forms simply submit
# natively instead of being enhanced.
set -euo pipefail

cd "$(dirname "$0")/../packages/fragment_client"
gleam build
