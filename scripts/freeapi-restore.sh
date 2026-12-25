#!/usr/bin/env bash
# Restore FreeLLMAPI from an encrypted backup. Nothing touches the production
# volume until you pass --promote --yes; the default path extracts into a
# staging directory so you can inspect first. See RESTORE_GUIDE.md.
#
# Usage:
#   ./scripts/freeapi-restore.sh --list
#   ./scripts/freeapi-restore.sh --verify   freellmapi-20261219-201500.tar.gz.enc
#   ./scripts/freeapi-restore.sh --extract  freellmapi-... --target ~/freellmapi-restore/test
#   ./scripts/freeapi-restore.sh --promote  freellmapi-... --yes
#
# --promote stops the app, snapshots the current data volume to
# $BACKUP_LOCAL_DIR/pre-restore-<stamp>.tar.gz.enc, swaps in the restored
# database, starts the app and waits for /api/ping.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FREEAPI_DIR="${FREEAPI_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
BACKUP_ENV_FILE="${BACKUP_ENV_FILE:-$HOME/.config/freellmapi/backup.env}"

# shellcheck disable=SC1090
[ -f "$BACKUP_ENV_FILE" ] && . "$BACKUP_ENV_FILE"

COMPOSE_FILE="${COMPOSE_FILE:-$FREEAPI_DIR/docker-compose.yml}"
SERVICE="${SERVICE:-freellmapi}"
BACKUP_LOCAL_DIR="${BACKUP_LOCAL_DIR:-$HOME/freellmapi-backups}"
DROPBOX_BACKUP_DIR="${DROPBOX_BACKUP_DIR:-/Apps/FreeLLMAPI-Backups}"
DROPBOX_API_BASE="${DROPBOX_API_BASE:-https://api.dropboxapi.com}"
DROPBOX_CONTENT_BASE="${DROPBOX_CONTENT_BASE:-https://content.dropboxapi.com}"
RESTORE_DIR="${RESTORE_DIR:-$HOME/freellmapi-restore}"
APP_PORT="${PORT:-3001}"

MODE=""
NAME=""
TARGET=""
PROMOTE=0
CONFIRM=0

while [ $# -gt 0 ]; do
  case "$1" in
    --list) MODE=list ;;
    --verify) MODE=verify; NAME="${2:-}"; shift ;;
    --extract) MODE=extract; NAME="${2:-}"; shift ;;
    --promote) MODE=promote; NAME="${2:-}"; shift ;;
    --target) TARGET="${2:-}"; shift ;;
    --yes) CONFIRM=1 ;;
    -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
fail() { printf '[%s] ERROR: %s\n' "$(date +%H:%M:%S)" "$*" >&2; exit 1; }

dropbox_enabled() {
  [ -n "${DROPBOX_APP_KEY:-}" ] && [ -n "${DROPBOX_APP_SECRET:-}" ] && [ -n "${DROPBOX_REFRESH_TOKEN:-}" ]
}

dropbox_token() {
  local resp
  resp="$(curl -sS --max-time 30 -X POST "$DROPBOX_API_BASE/oauth2/token" \
    --data-urlencode "grant_type=refresh_token" \
    --data-urlencode "refresh_token=$DROPBOX_REFRESH_TOKEN" \
    --data-urlencode "client_id=$DROPBOX_APP_KEY" \
    --data-urlencode "client_secret=$DROPBOX_APP_SECRET")" ||
    fail "Dropbox token request failed (network)."
  local token
  token="$(printf '%s' "$resp" | node -e '
    let r = ""; process.stdin.on("data", c => r += c).on("end", () => {
      try { const v = JSON.parse(r).access_token; if (v) console.log(v); } catch {}
    });')"
  [ -n "$token" ] || fail "Dropbox refused the refresh token."
  printf '%s' "$token"
}

list_backups() {
  if dropbox_enabled; then
    local token resp
    token="$(dropbox_token)"
    for dir in daily weekly; do
      resp="$(curl -sS --max-time 60 -X POST "$DROPBOX_API_BASE/2/files/list_folder" \
        -H "Authorization: Bearer $token" -H "Content-Type: application/json" \
        -d "$(node -e 'console.log(JSON.stringify({path:process.argv[1],recursive:false,include_deleted:false}))' "$DROPBOX_BACKUP_DIR/$dir")")"
      printf '%s' "$resp" | DIR="$dir" node -e '
        let r = ""; process.stdin.on("data", c => r += c).on("end", () => {
          try { for (const e of JSON.parse(r).entries || [])
            if (e[".tag"] === "file" && e.name.endsWith(".tar.gz.enc"))
              console.log(process.env.DIR.padEnd(7) + e.name + "  " + e.size + " bytes"); } catch {}
        });'
    done
  else
    find "$BACKUP_LOCAL_DIR" -maxdepth 2 -type f -name 'freellmapi-*.tar.gz.enc' 2>/dev/null |
      sed "s|$BACKUP_LOCAL_DIR/||" | sort
  fi
}

fetch_backup() {
  local name="$1" dest="$2"
  mkdir -p "$dest"
  if [ -f "$BACKUP_LOCAL_DIR/$name" ]; then
    cp "$BACKUP_LOCAL_DIR/$name" "$dest/$name"
  elif [ -f "$BACKUP_LOCAL_DIR/weekly/$name" ]; then
    cp "$BACKUP_LOCAL_DIR/weekly/$name" "$dest/$name"
  elif dropbox_enabled; then
    local token
    token="$(dropbox_token)"
    log "downloading $name from Dropbox"
    curl -sS --max-time 600 --fail-with-body -X POST "$DROPBOX_CONTENT_BASE/2/files/download" \
      -H "Authorization: Bearer $token" \
      -H "Dropbox-API-Arg: $(node -e 'console.log(JSON.stringify({path:process.argv[1]}))' "$DROPBOX_BACKUP_DIR/daily/$name")" \
      -o "$dest/$name" || fail "download failed: $name"
  else
    fail "backup not found locally and Dropbox is not configured: $name"
  fi

  # Sidecar checksum when we have one; the decrypt test below always runs.
  local side=""
  [ -f "$BACKUP_LOCAL_DIR/$name.sha256" ] && side="$BACKUP_LOCAL_DIR/$name.sha256"
  [ -f "$BACKUP_LOCAL_DIR/weekly/$name.sha256" ] && side="$BACKUP_LOCAL_DIR/weekly/$name.sha256"
  if [ -n "$side" ]; then
    local want got
    want="$(cut -d' ' -f1 "$side")"
    got="$(sha256sum "$dest/$name" | cut -d' ' -f1)"
    [ "$want" = "$got" ] || fail "checksum mismatch for $name (file corrupt or truncated)."
    log "checksum ok"
  else
    log "no .sha256 sidecar found; relying on the decrypt test"
  fi
}

decrypt_and_extract() {
  local src="$1" out="$2"
  [ -n "${BACKUP_PASSPHRASE:-}" ] || fail "BACKUP_PASSPHRASE is not set."
  mkdir -p "$out"
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 300000 -in "$src" -out "$out/.payload.tar.gz" \
    -pass env:BACKUP_PASSPHRASE 2>/dev/null ||
    fail "decryption failed: wrong passphrase or corrupt file."
  tar xzf "$out/.payload.tar.gz" -C "$out" || fail "payload is not a valid tar.gz."
  rm -f "$out/.payload.tar.gz"
  [ -f "$out/data/freeapi.db" ] || fail "archive does not contain data/freeapi.db"
  log "extracted to $out"
}

volume_name() {
  local proj vol
  proj="$(docker compose -f "$COMPOSE_FILE" config --format json 2>/dev/null |
    node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{try{console.log(JSON.parse(r).name||"")}catch{}})')"
  vol="$(docker volume ls -q --filter "label=com.docker.compose.project=${proj:-freellmapi}" |
    grep -E 'freellmapi-data$' | head -n1)"
  [ -n "$vol" ] || vol="$(docker volume ls -q | grep -E 'freellmapi-data$' | head -n1)"
  [ -n "$vol" ] || fail "could not find the freellmapi-data volume."
  printf '%s' "$vol"
}

promote() {
  local extract="$1"
  [ "$CONFIRM" = "1" ] || fail "refusing to touch the running install without --yes."
  [ -n "${BACKUP_PASSPHRASE:-}" ] || fail "BACKUP_PASSPHRASE is not set."

  local vol stamp snapshot
  vol="$(volume_name)"
  stamp="$(date +%Y%m%d-%H%M%S)"
  snapshot="$BACKUP_LOCAL_DIR/pre-restore-$stamp.tar.gz.enc"
  mkdir -p "$BACKUP_LOCAL_DIR"

  log "snapshotting current volume ($vol) before any change"
  docker run --rm -v "$vol:/data:ro" -v "$BACKUP_LOCAL_DIR:/out" alpine \
    tar czf "/out/pre-restore-$stamp.tar.gz" -C /data . >/dev/null ||
    fail "could not snapshot the current volume; nothing was changed."
  openssl enc -aes-256-cbc -pbkdf2 -iter 300000 -salt \
    -in "$BACKUP_LOCAL_DIR/pre-restore-$stamp.tar.gz" -out "$snapshot" \
    -pass env:BACKUP_PASSPHRASE
  rm -f "$BACKUP_LOCAL_DIR/pre-restore-$stamp.tar.gz"
  log "safety snapshot: $snapshot"

  log "stopping the app"
  docker compose -f "$COMPOSE_FILE" stop "$SERVICE" >/dev/null

  log "writing restored database into the volume"
  docker compose -f "$COMPOSE_FILE" run --rm --no-deps -T \
    -v "$extract:/restore:ro" --entrypoint sh "$SERVICE" -c '
      rm -f /app/server/data/freeapi.db-wal /app/server/data/freeapi.db-shm
      cp /restore/data/freeapi.db /app/server/data/freeapi.db
      chown 1000:1000 /app/server/data/freeapi.db 2>/dev/null || true
      chmod 600 /app/server/data/freeapi.db 2>/dev/null || true
    ' >/dev/null || fail "could not write the database; roll back with: $snapshot"

  log "starting the app"
  docker compose -f "$COMPOSE_FILE" start "$SERVICE" >/dev/null

  # Probe the port compose actually published. $PORT in this shell is not the
  # project's .env, so a stack that publishes 3102 used to be reported as
  # "did not become healthy" even though the restore had worked.
  local probe="$APP_PORT" published
  published="$(docker compose -f "$COMPOSE_FILE" port "$SERVICE" 3001 2>/dev/null | tail -n1)"
  [ -n "$published" ] && probe="${published##*:}"

  local ok=0
  for _ in $(seq 1 60); do
    if curl -fsS --max-time 3 "http://127.0.0.1:$probe/api/ping" >/dev/null 2>&1; then ok=1; break; fi
    sleep 2
  done
  if [ "$ok" != "1" ]; then
    local health
    health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{end}}' \
      "$(docker compose -f "$COMPOSE_FILE" ps -q "$SERVICE" 2>/dev/null)" 2>/dev/null)"
    [ "$health" = "healthy" ] && ok=1
  fi
  if [ "$ok" = "1" ]; then
    log "restore complete; /api/ping answers on port $probe"
  else
    fail "app did not become healthy. Roll back: ./scripts/freeapi-restore.sh --promote <snapshot> --yes"
  fi
  if [ -f "$extract/config/.env" ]; then
    log "NOTE: the backup also contains config/.env. Compare it with $FREEAPI_DIR/.env"
    log "      before copying: the current ENCRYPTION_KEY must match the restored database."
  fi
}

case "$MODE" in
  list) list_backups ;;
  verify)
    [ -n "$NAME" ] || fail "--verify needs a backup name"
    fetch_backup "$NAME" "$RESTORE_DIR/verify"
    BACKUP_PASSPHRASE="${BACKUP_PASSPHRASE:-}" openssl enc -d -aes-256-cbc -pbkdf2 -iter 300000 \
      -in "$RESTORE_DIR/verify/$NAME" -out "$RESTORE_DIR/verify/payload.tar.gz" \
      -pass env:BACKUP_PASSPHRASE 2>/dev/null || fail "decryption failed."
    tar tzf "$RESTORE_DIR/verify/payload.tar.gz" >/dev/null || fail "payload is not a valid tar.gz."
    rm -f "$RESTORE_DIR/verify/payload.tar.gz"
    log "verified: $NAME decrypts and unpacks"
    ;;
  extract)
    [ -n "$NAME" ] || fail "--extract needs a backup name"
    TARGET="${TARGET:-$RESTORE_DIR/$NAME.extracted}"
    fetch_backup "$NAME" "$RESTORE_DIR/fetch"
    decrypt_and_extract "$RESTORE_DIR/fetch/$NAME" "$TARGET"
    ;;
  promote)
    [ -n "$NAME" ] || fail "--promote needs a backup name"
    TARGET="${TARGET:-$RESTORE_DIR/$NAME.extracted}"
    if [ ! -f "$TARGET/data/freeapi.db" ]; then
      fetch_backup "$NAME" "$RESTORE_DIR/fetch"
      decrypt_and_extract "$RESTORE_DIR/fetch/$NAME" "$TARGET"
    fi
    promote "$TARGET"
    ;;
  *) fail "pick one of --list, --verify, --extract, --promote (see --help)" ;;
esac
