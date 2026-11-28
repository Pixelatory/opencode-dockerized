#!/usr/bin/env bash
set -euo pipefail

HOST_CONFIG_DIR="${OPENCODE_HOST_CONFIG_MOUNT:-/host-config}"
CONFIG_DIR="${HOME}/.config/opencode"

mkdir -p "$CONFIG_DIR"

# Serialize symlink setup when more than one container shares the same state
# directory. Read-write mode mounts the host config directly, so it has no
# symlinks to build and must not create a lock file in the host config.
locked=0
if [[ "${OPENCODE_CONFIG_RW:-0}" != "1" ]]; then
  exec 9>"$CONFIG_DIR/.entrypoint.lock"
  flock 9
  locked=1

  # Expose the host's config inside a writable directory using symlinks. This
  # keeps settings shared while still allowing OpenCode to write service.json.
  if [[ -d "$HOST_CONFIG_DIR" ]]; then
    # Remove symlinks left by a previous container run.
    find "$CONFIG_DIR" -mindepth 1 -maxdepth 1 -type l -delete

    while IFS= read -r -d '' entry; do
      name="${entry##*/}"
      # The managed service config is container-specific, not a user setting.
      [[ "$name" == "service.json" || "$name" == ".entrypoint.lock" ]] && continue

      rm -rf "$CONFIG_DIR/$name"
      ln -s "$entry" "$CONFIG_DIR/$name"
    done < <(find "$HOST_CONFIG_DIR" -mindepth 1 -maxdepth 1 -print0)
  fi
fi

# Give the container's managed service a free loopback port. Without this, a
# host OpenCode service already using the default port would collide when the
# container uses host networking.
port="${OPENCODE_SERVICE_PORT:-}"
if [[ -n "$port" && ! "$port" =~ ^[0-9]+$ ]]; then
  echo "OPENCODE_SERVICE_PORT must be a number, got: $port" >&2
  exit 1
fi
if [[ -n "$port" ]] && (( port < 1 || port > 65535 )); then
  echo "OPENCODE_SERVICE_PORT must be between 1 and 65535, got: $port" >&2
  exit 1
fi
if [[ -z "$port" ]]; then
  port="$(python3 - <<'PY'
import socket

with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    print(sock.getsockname()[1])
PY
)"
fi

password="$(python3 - <<'PY'
import secrets

print(secrets.token_hex(32))
PY
)"

printf '{"port": %s, "password": "%s"}\n' "$port" "$password" > "$CONFIG_DIR/service.json"

# Import host credentials exported by the launcher into this container's own
# database. OpenCode V2 stores credentials in SQLite, so the legacy auth.json
# file cannot share them.
AUTH_IMPORT_FILE="${HOME}/.local/share/opencode/auth-import.json"
if [[ -s "$AUTH_IMPORT_FILE" ]]; then
  mapfile -t credentials < <(python3 - "$AUTH_IMPORT_FILE" <<'PY'
import json
import sys

try:
    items = json.load(open(sys.argv[1]))
except Exception:
    sys.exit(0)
if not isinstance(items, list):
    sys.exit(0)
for item in items:
    if isinstance(item, dict):
        print(f"{item.get('integrationID', '')}\t{item.get('id', '')}")
PY
)
  if (( ${#credentials[@]} > 0 )); then
    # auth import skips credentials that already exist, so remove the matching
    # saved account first to pick up a rotated or re-authenticated key.
    for entry in "${credentials[@]}"; do
      integration="${entry%%$'\t'*}"
      credential="${entry#*$'\t'}"
      if [[ -n "$integration" && -n "$credential" ]]; then
        opencode auth logout --standalone "$integration" "$credential" \
          </dev/null >/dev/null 2>&1 || true
      fi
    done
    if opencode auth import --standalone "$AUTH_IMPORT_FILE" \
         </dev/null >/dev/null 2>&1; then
      rm -f "$AUTH_IMPORT_FILE"
    else
      echo "Warning: failed to import shared credentials from $AUTH_IMPORT_FILE" >&2
    fi
  else
    rm -f "$AUTH_IMPORT_FILE"
  fi
fi

if [[ "$locked" == "1" ]]; then
  flock -u 9
  exec 9>&-
fi

exec "$@"
