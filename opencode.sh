#!/usr/bin/env bash
set -euo pipefail

IMAGE="${OPENCODE_IMAGE:-ghcr.io/anomalyco/opencode:latest}"

# Project dir = first arg if it's a directory, otherwise current directory.
if [[ $# -gt 0 && -d "$1" ]]; then
  PROJECT_DIR="$(cd "$1" && pwd)"; shift
else
  PROJECT_DIR="$(pwd)"
fi

HOST_CONFIG_DIR="${OPENCODE_HOST_CONFIG_DIR:-$HOME/.config/opencode}"
HOST_DATA_DIR="${OPENCODE_HOST_DATA_DIR:-$HOME/.local/share/opencode}"

mkdir -p "$HOST_CONFIG_DIR" "$HOST_DATA_DIR"

# Global config read-only by default (safer); set OPENCODE_CONFIG_RW=1 to allow edits.
CONFIG_MODE="ro"; [[ "${OPENCODE_CONFIG_RW:-0}" == "1" ]] && CONFIG_MODE="rw"

exec docker run --rm -it \
  --user "$(id -u):$(id -g)" \
  -e HOME=/tmp \
  -e OPENCODE_CONFIG_DIR=/config \
  -e XDG_DATA_HOME=/data \
  -e XDG_CACHE_HOME=/tmp/cache \
  -e TMPDIR=/tmp \
  -v "$PROJECT_DIR:/workspace" \
  -v "$HOST_CONFIG_DIR:/config:$CONFIG_MODE" \
  -v "$HOST_DATA_DIR:/data/opencode" \
  -w /workspace \
  "$IMAGE" \
  "$@"
