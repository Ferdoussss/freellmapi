#!/bin/sh
# Entrypoint for the `altare` image variant.
#
# Altare runs containers with a restricted capability set, so the main image's
# `setpriv --reuid=node --regid=node` drop fails with
# "setpriv: setresgid failed: Operation not permitted" and the container dies
# before the server starts. This image is therefore built to run as the
# unprivileged `node` user (uid 1000) from the start, with a node-owned /data.
# Nothing here switches user or group, chowns a path, or needs elevated
# privileges: it verifies the assumptions and execs the server. If a mounted
# volume is not writable by uid 1000, startup stops with an actionable message
# instead of trying to repair ownership or falling back to root.
set -eu

DB_PATH="${FREEAPI_DB_PATH:-/data/freeapi.db}"
DATA_DIR="$(dirname "$DB_PATH")"

# HOST_BIND is the Altare-facing spelling; the server itself reads HOST.
# Bind the platform-visible interface rather than the dual-stack '::' default.
HOST="${HOST:-${HOST_BIND:-0.0.0.0}}"
PORT="${PORT:-3001}"
export HOST PORT
# This container is published by the platform, never loopback-only. Keeping the
# flag off loopback preserves the first-run setup-code requirement instead of
# silently treating a remote sign-up as a local one.
FREELLMAPI_HOST_BIND="${FREELLMAPI_HOST_BIND:-$HOST}"
export FREELLMAPI_HOST_BIND

fail() {
  printf 'altare-entrypoint: %s\n' "$*" >&2
  exit 1
}

uid="$(id -u)"
gid="$(id -g)"

if [ "$uid" = "0" ]; then
  fail "refusing to start as root (uid 0). This image is built for the unprivileged node user (uid 1000) and does not require or support root. Run the container with its default user (USER node); do not pass --user 0."
fi

if ! mkdir -p "$DATA_DIR" 2>/dev/null; then
  fail "cannot create the data directory $DATA_DIR as uid=$uid gid=$gid. Mount the persistent volume at /data (not a read-only mount) and make it writable by uid 1000."
fi
[ -d "$DATA_DIR" ] || fail "the data path $DATA_DIR is not a directory."

probe="$DATA_DIR/.altare-write-probe.$$"
if ! ( : > "$probe" ) 2>/dev/null; then
  owner="$(stat -c '%u:%g mode %a' "$DATA_DIR" 2>/dev/null || echo unknown)"
  fail "the data directory $DATA_DIR is not writable by uid=$uid gid=$gid (owner: $owner). Set the Altare volume's ownership to uid 1000 / gid 1000 (or use the platform's volume-owner setting for user 1000). This image never runs as root and never chowns a mounted volume, so the platform has to provide a writable directory."
fi
rm -f "$probe"

if [ -e "$DB_PATH" ] && [ ! -w "$DB_PATH" ]; then
  owner="$(stat -c '%u:%g mode %a' "$DB_PATH" 2>/dev/null || echo unknown)"
  fail "the database file $DB_PATH exists but is not writable by uid=$uid gid=$gid (owner: $owner). Give the file on the /data volume uid 1000 ownership; do not delete it to work around the permission error, that loses the installation."
fi

# Production must use the operator's key. This variant never generates one at
# startup: a key that changes between restarts makes every stored provider key
# undecryptable. In non-production the server keeps its local .encryption-key
# file next to the database (inside /data), which is reused across restarts.
if [ "${NODE_ENV:-production}" = "production" ]; then
  key="${ENCRYPTION_KEY:-}"
  case "$key" in
    ''|'your-64-char-hex-key-here'|'replace-with-64-char-hex')
      fail "ENCRYPTION_KEY is not set. Provide a persistent 64-character hexadecimal secret (32 bytes) and keep the same value across every restart: node -e \"console.log(require('crypto').randomBytes(32).toString('hex'))\". Changing it makes stored provider keys undecryptable."
      ;;
  esac
  case "$key" in
    *[!0-9a-fA-F]*) fail "ENCRYPTION_KEY contains non-hexadecimal characters; expected 64 hex characters (32 bytes)." ;;
  esac
  if [ "${#key}" -ne 64 ]; then
    fail "ENCRYPTION_KEY must be 64 hexadecimal characters (32 bytes); got ${#key}."
  fi
fi

printf 'altare-entrypoint: uid=%s gid=%s data=%s db=%s host=%s port=%s\n' \
  "$uid" "$gid" "$DATA_DIR" "$DB_PATH" "$HOST" "$PORT" >&2

exec "$@"
