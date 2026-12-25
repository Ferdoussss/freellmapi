#!/bin/sh
# Entrypoint for the experimental `altare-root` image variant.
#
# This variant exists for one reason: some platforms cannot set the ownership of
# the persistent volume, and their /data arrives owned by root. The `altare`
# image needs uid 1000 to own /data; this one runs the server as uid 0 from the
# first instruction, so a root-owned /data is writable with no chown, no
# setpriv/su/gosu/sudo and no capability beyond what the platform grants.
#
# What it does: verify the data directory and database are writable by the
# current uid, require a persistent ENCRYPTION_KEY in production, print the
# ownership and effective capabilities for diagnosis, then exec the server. It
# never changes user or group, never chowns, and never deletes the database.
#
# Running as root is a real security regression: see ALTARE_ROOT_EXPERIMENTAL.md
# and prefer the `:altare` image whenever the volume can be owned by uid 1000.
set -eu

DB_PATH="${FREEAPI_DB_PATH:-/data/freeapi.db}"
DATA_DIR="$(dirname "$DB_PATH")"

# HOST_BIND is the Altare-facing spelling; the server itself reads HOST.
HOST="${HOST:-${HOST_BIND:-0.0.0.0}}"
PORT="${PORT:-3001}"
export HOST PORT
# This container is published by the platform, never loopback-only. Keeping the
# flag off loopback preserves the first-run setup-code requirement instead of
# silently treating a remote sign-up as a local one.
FREELLMAPI_HOST_BIND="${FREELLMAPI_HOST_BIND:-$HOST}"
export FREELLMAPI_HOST_BIND

# The database, backups and the local key file all hold secrets. A root process
# would otherwise create them 0644 and make them readable to anything else in
# the container.
umask 077

fail() {
  printf 'altare-root-entrypoint: %s\n' "$*" >&2
  exit 1
}

uid="$(id -u)"
gid="$(id -g)"

# Effective capabilities are the whole story when running as root under a
# restricted runtime: root can write a directory it does not own only with
# CAP_DAC_OVERRIDE. Print them so a failure report explains itself.
caps() {
  hex="$(awk '/^CapEff:/ { print $2; exit }' /proc/self/status 2>/dev/null || true)"
  if [ -z "$hex" ]; then
    printf 'unknown'
    return 0
  fi
  node -e '
    const bits = {
      0: "chown", 1: "dac_override", 2: "dac_read_search", 3: "fowner",
      6: "setgid", 7: "setuid", 19: "sys_ptrace", 21: "sys_admin",
    };
    const value = BigInt("0x" + (process.argv[1] || "0"));
    const on = Object.entries(bits)
      .filter(([bit]) => ((value >> BigInt(bit)) & 1n) === 1n)
      .map(([, name]) => name);
    process.stdout.write(`${process.argv[1]}=${on.length ? on.join(",") : "none"}`);
  ' "$hex" 2>/dev/null || printf '%s=unknown' "$hex"
}

if [ "$uid" != "0" ]; then
  printf 'altare-root-entrypoint: notice: running as uid=%s gid=%s, not root. This variant is built to run as root so it can write a root-owned /data; continuing only because the data directory is writable by this user.\n' "$uid" "$gid" >&2
fi

if ! mkdir -p "$DATA_DIR" 2>/dev/null; then
  fail "cannot create the data directory $DATA_DIR as uid=$uid gid=$gid. Mount the persistent volume at /data (not a read-only mount)."
fi
[ -d "$DATA_DIR" ] || fail "the data path $DATA_DIR is not a directory."

probe="$DATA_DIR/.altare-root-write-probe.$$"
if ! ( : > "$probe" ) 2>/dev/null; then
  owner="$(stat -c '%u:%g mode %a' "$DATA_DIR" 2>/dev/null || echo unknown)"
  fail "the data directory $DATA_DIR is not writable by uid=$uid gid=$gid (owner: $owner, CapEff: $(caps)). This variant runs as root and never chowns a mounted volume, so it needs either a root-owned directory or CAP_DAC_OVERRIDE. If the volume belongs to another user (for example uid 1000 left behind by the non-root image), the platform has to give it back to root, or use the non-root :altare image with a volume owned by uid 1000. Do not delete the database to work around this."
fi
rm -f "$probe"

if [ -e "$DB_PATH" ] && [ ! -w "$DB_PATH" ]; then
  owner="$(stat -c '%u:%g mode %a' "$DB_PATH" 2>/dev/null || echo unknown)"
  fail "the database file $DB_PATH exists but is not writable by uid=$uid gid=$gid (owner: $owner, CapEff: $(caps)). Fix the file's ownership on the volume; do not delete it, that loses the installation."
fi

# Optional dump target: the pump writes here, so it has to be writable too.
if [ -n "${FREEAPI_DB_BACKUP_PATH:-}" ]; then
  backup_dir="$(dirname "$FREEAPI_DB_BACKUP_PATH")"
  if ! mkdir -p "$backup_dir" 2>/dev/null || ! ( : > "$backup_dir/.altare-root-write-probe.$$" ) 2>/dev/null; then
    owner="$(stat -c '%u:%g mode %a' "$backup_dir" 2>/dev/null || echo unknown)"
    fail "the backup directory $backup_dir is not writable by uid=$uid gid=$gid (owner: $owner, CapEff: $(caps)). Point FREEAPI_DB_BACKUP_PATH at a path inside the /data volume."
  fi
  rm -f "$backup_dir/.altare-root-write-probe.$$"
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

owner="$(stat -c '%u:%g mode %a' "$DATA_DIR" 2>/dev/null || echo unknown)"
printf 'altare-root-entrypoint: uid=%s gid=%s data=%s owner=%s caps=%s db=%s host=%s port=%s\n' \
  "$uid" "$gid" "$DATA_DIR" "$owner" "$(caps)" "$DB_PATH" "$HOST" "$PORT" >&2

if [ "$uid" = "0" ]; then
  printf 'altare-root-entrypoint: WARNING: the server runs as root (uid 0) by design. A compromise of the application now has full control of this container and read/write access to every file in %s, including the encryption key and the provider credentials. Use the :altare image with a uid 1000 volume wherever that is possible.\n' "$DATA_DIR" >&2
fi

exec "$@"
