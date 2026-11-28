#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OPENCODE_VERSION="${OPENCODE_VERSION:-$(<"$SCRIPT_DIR/VERSION")}"
IMAGE="${IMAGE:-opencode-ubuntu:${OPENCODE_VERSION}}"

if [[ ! "$OPENCODE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Invalid OPENCODE_VERSION '$OPENCODE_VERSION' (check $SCRIPT_DIR/VERSION)" >&2
  exit 1
fi

exec docker build \
  --build-arg OPENCODE_VERSION="$OPENCODE_VERSION" \
  --build-arg USER_UID="$(id -u)" \
  --build-arg USER_GID="$(id -g)" \
  -t "$IMAGE" \
  "$SCRIPT_DIR"
