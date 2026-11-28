#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OPENCODE_VERSION="${OPENCODE_VERSION:-$(<"$SCRIPT_DIR/VERSION")}"
IMAGE="${OPENCODE_IMAGE:-opencode-ubuntu:${OPENCODE_VERSION}}"

if [[ ! "$OPENCODE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Invalid OPENCODE_VERSION '$OPENCODE_VERSION' (check $SCRIPT_DIR/VERSION)" >&2
  exit 1
fi

# Project dir = first arg if it's a directory, otherwise current directory.
if [[ $# -gt 0 && -d "$1" ]]; then
  PROJECT_DIR="$(cd "$1" && pwd)"; shift
else
  PROJECT_DIR="$(pwd)"
fi

HOST_CONFIG_DIR="${OPENCODE_HOST_CONFIG_DIR:-$HOME/.config/opencode}"
CONTAINER_STATE_DIR="${OPENCODE_CONTAINER_STATE_DIR:-$HOME/.local/share/opencode-docker}"

mkdir -p "$HOST_CONFIG_DIR" \
         "$CONTAINER_STATE_DIR/config" \
         "$CONTAINER_STATE_DIR/data" \
         "$CONTAINER_STATE_DIR/state" \
         "$CONTAINER_STATE_DIR/cache"

touch "$CONTAINER_STATE_DIR/bash_history" \
      "$CONTAINER_STATE_DIR/config/service.json"

# Drop service registration/locks left by a previous container run. The host's
# OpenCode service is intentionally not shared, so the container starts its own.
rm -f "$CONTAINER_STATE_DIR/state/service.json"
rm -rf "$CONTAINER_STATE_DIR/state/locks"

# Load optional host env file (for example API keys or proxy settings).
ENV_FILE="${OPENCODE_ENV_FILE:-$HOST_CONFIG_DIR/opencode.env}"
if [[ -r "$ENV_FILE" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
fi

# Global config read-only by default (safer); set OPENCODE_CONFIG_RW=1 to allow edits.
CONFIG_RW="0"
[[ "${OPENCODE_CONFIG_RW:-0}" == "1" ]] && CONFIG_RW="1"

DOCKER_ARGS=(
  --rm
  -it
  --init
  --hostname ubuntu
  --user "$(id -u):$(id -g)"
  -e HOME=/home/opencode
  -e HISTFILE=/home/opencode/.bash_history
  -e TERM="${TERM:-xterm-256color}"
  -e COLORTERM="${COLORTERM:-truecolor}"
  -v "$PROJECT_DIR:/workspace"
  -v "$CONTAINER_STATE_DIR/data:/home/opencode/.local/share/opencode"
  -v "$CONTAINER_STATE_DIR/state:/home/opencode/.local/state/opencode"
  -v "$CONTAINER_STATE_DIR/cache:/home/opencode/.cache/opencode"
  -v "$CONTAINER_STATE_DIR/bash_history:/home/opencode/.bash_history"
  -w /workspace
  --network host
)

if [[ "$CONFIG_RW" == "1" ]]; then
  # Edit the host config directly, but keep service.json container-local.
  touch "$HOST_CONFIG_DIR/service.json"
  DOCKER_ARGS+=(
    -e OPENCODE_CONFIG_RW=1
    -v "$HOST_CONFIG_DIR:/home/opencode/.config/opencode:rw"
    -v "$CONTAINER_STATE_DIR/config/service.json:/home/opencode/.config/opencode/service.json:rw"
  )
else
  # Read-only host config, exposed through symlinks by the entrypoint.
  DOCKER_ARGS+=(
    -e OPENCODE_CONFIG_RW=0
    -v "$HOST_CONFIG_DIR:/host-config:ro"
    -v "$CONTAINER_STATE_DIR/config:/home/opencode/.config/opencode"
  )
fi

# Pass through proxy settings when present.
for var in HTTP_PROXY HTTPS_PROXY ALL_PROXY NO_PROXY http_proxy https_proxy all_proxy no_proxy; do
  if [[ -n "${!var:-}" ]]; then
    DOCKER_ARGS+=(-e "$var")
  fi
done

# OpenCode's CLI-to-service connection uses loopback, so it must never be proxied.
ensure_loopback_no_proxy() {
  local value="$1" host
  for host in localhost 127.0.0.1 ::1; do
    case ",$value," in
      *",$host,"*) ;;
      *) value="${value:+$value,}$host" ;;
    esac
  done
  printf '%s' "$value"
}

if [[ -n "${NO_PROXY:-}${no_proxy:-}" ]]; then
  DOCKER_ARGS+=(
    -e "NO_PROXY=$(ensure_loopback_no_proxy "${NO_PROXY:-}")"
    -e "no_proxy=$(ensure_loopback_no_proxy "${no_proxy:-}")"
  )
fi

# Custom CA file used by proxy or destination TLS.
if [[ -n "${NODE_EXTRA_CA_CERTS:-}" && -f "${NODE_EXTRA_CA_CERTS:-}" ]]; then
  DOCKER_ARGS+=(
    -e NODE_EXTRA_CA_CERTS=/etc/opencode-ca.pem
    -v "$NODE_EXTRA_CA_CERTS:/etc/opencode-ca.pem:ro"
  )
fi

# Pass through web search provider credentials when present.
for var in \
  EXA_API_KEY \
  FIRECRAWL_API_KEY \
  PARALLEL_API_KEY \
  TAVILY_API_KEY \
  TINYFISH_API_KEY \
  OPENCODE_MODEL \
  OPENCODE_API_KEY \
  OPENCODE_SERVICE_PORT
do
  if [[ -n "${!var:-}" ]]; then
    DOCKER_ARGS+=(-e "$var")
  fi
done

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "Image '$IMAGE' not found. Run ./build.sh first." >&2
  exit 1
fi

# Share provider credentials but not the host session database. OpenCode V2
# stores credentials in its SQLite database, so export them from the host and
# let the entrypoint import them into the container's isolated database.
AUTH_IMPORT_FILE="$CONTAINER_STATE_DIR/data/auth-import.json"
umask 077
HOST_OPENCODE_BIN="${OPENCODE_HOST_CLI:-}"
if [[ -z "$HOST_OPENCODE_BIN" ]] && command -v opencode >/dev/null 2>&1; then
  HOST_OPENCODE_BIN="$(command -v opencode)"
fi
if [[ -z "$HOST_OPENCODE_BIN" && -x "$HOME/.opencode/bin/opencode" ]]; then
  HOST_OPENCODE_BIN="$HOME/.opencode/bin/opencode"
fi
if [[ -n "$HOST_OPENCODE_BIN" ]] \
   && "$HOST_OPENCODE_BIN" auth export --standalone >"$AUTH_IMPORT_FILE" 2>/dev/null; then
  if [[ ! -s "$AUTH_IMPORT_FILE" || "$(tr -d '[:space:]' <"$AUTH_IMPORT_FILE")" == "[]" ]]; then
    rm -f "$AUTH_IMPORT_FILE"
    echo "Note: no saved host credentials to share; authenticate inside the container." >&2
  fi
else
  rm -f "$AUTH_IMPORT_FILE"
  echo "Note: could not export host credentials; authenticate inside the container." >&2
fi

# Remove an empty auth.json placeholder left by earlier versions. Real files are
# kept for older images.
if [[ -f "$CONTAINER_STATE_DIR/data/auth.json" && ! -s "$CONTAINER_STATE_DIR/data/auth.json" ]]; then
  rm -f "$CONTAINER_STATE_DIR/data/auth.json"
fi

exec docker run "${DOCKER_ARGS[@]}" "$IMAGE" "$@"
