#!/usr/bin/env bash
# Encrypted, database-consistent backup of FreeLLMAPI, uploaded to a private
# Dropbox folder. See DROPBOX_BACKUP_GUIDE.md for setup and RESTORE_GUIDE.md
# for recovery.
#
# Usage:
#   ./scripts/freeapi-backup.sh              # daily backup
#   ./scripts/freeapi-backup.sh --weekly     # daily + weekly copy
#   ./scripts/freeapi-backup.sh --local-only # skip Dropbox (keeps local copies)
#   ./scripts/freeapi-backup.sh --dry-run    # build and verify, upload nothing
#
# Exit codes: 0 success, 1 failure (reason on stderr and in the log file).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FREEAPI_DIR="${FREEAPI_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
BACKUP_ENV_FILE="${BACKUP_ENV_FILE:-$HOME/.config/freellmapi/backup.env}"

# shellcheck disable=SC1090
[ -f "$BACKUP_ENV_FILE" ] && . "$BACKUP_ENV_FILE"

COMPOSE_FILE="${COMPOSE_FILE:-$FREEAPI_DIR/docker-compose.yml}"
SERVICE="${SERVICE:-freellmapi}"
BACKUP_LOCAL_DIR="${BACKUP_LOCAL_DIR:-$HOME/freellmapi-backups}"
BACKUP_KEEP_DAILY="${BACKUP_KEEP_DAILY:-7}"
BACKUP_KEEP_WEEKLY="${BACKUP_KEEP_WEEKLY:-4}"
DROPBOX_BACKUP_DIR="${DROPBOX_BACKUP_DIR:-/Apps/FreeLLMAPI-Backups}"
DROPBOX_API_BASE="${DROPBOX_API_BASE:-https://api.dropboxapi.com}"
DROPBOX_CONTENT_BASE="${DROPBOX_CONTENT_BASE:-https://content.dropboxapi.com}"
BACKUP_MODE="${BACKUP_MODE:-auto}"   # auto | dropbox | local
DB_PATH_IN_CONTAINER="${DB_PATH_IN_CONTAINER:-/app/server/data/freeapi.db}"

WEEKLY=0
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --weekly) WEEKLY=1 ;;
    --local-only) BACKUP_MODE=local ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

STAMP="$(date +%Y%m%d-%H%M%S)"
NAME="freellmapi-$STAMP.tar.gz.enc"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
fail() { printf '[%s] ERROR: %s\n' "$(date +%H:%M:%S)" "$*" >&2; exit 1; }

json_get() {
  # json_get <field> — reads JSON on stdin, prints a top-level string field.
  node -e '
    let raw = "";
    process.stdin.on("data", (c) => (raw += c)).on("end", () => {
      try { const v = JSON.parse(raw)[process.argv[1]]; if (v != null) console.log(v); }
      catch { /* empty output on bad JSON */ }
    });
  ' "$1"
}

dropbox_enabled() {
  [ "$BACKUP_MODE" = "local" ] && return 1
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
  token="$(printf '%s' "$resp" | json_get access_token)"
  [ -n "$token" ] || fail "Dropbox refused the refresh token. Re-run scripts/dropbox-authorize.sh."
  printf '%s' "$token"
}

dropbox_api() {
  # dropbox_api <endpoint> <json-body> — prints response body.
  local token="$1" endpoint="$2" body="$3"
  curl -sS --max-time 60 -X POST "$DROPBOX_API_BASE/2/$endpoint" \
    -H "Authorization: Bearer $token" \
    -H "Content-Type: application/json" \
    -d "$body"
}

require_tools() {
  for cmd in tar openssl sha256sum node curl; do
    command -v "$cmd" >/dev/null 2>&1 || fail "missing required command: $cmd"
  done
}

check_passphrase() {
  [ -n "${BACKUP_PASSPHRASE:-}" ] || fail "BACKUP_PASSPHRASE is not set (see DROPBOX_BACKUP_GUIDE.md)."
  [ "${#BACKUP_PASSPHRASE}" -ge 16 ] || fail "BACKUP_PASSPHRASE must be at least 16 characters."
}

# Consistent dump: SQLite's online backup API inside the running container, so a
# write in flight cannot produce a torn file. Falls back to BACKUP_DB_FILE, which
# tests and offline runs use.
dump_database() {
  local out="$1"
  if [ -n "${BACKUP_DB_FILE:-}" ]; then
    [ -f "$BACKUP_DB_FILE" ] || fail "BACKUP_DB_FILE does not exist: $BACKUP_DB_FILE"
    cp "$BACKUP_DB_FILE" "$out"
    return
  fi
  docker compose -f "$COMPOSE_FILE" ps -q "$SERVICE" >/dev/null 2>&1 ||
    fail "container for service '$SERVICE' is not running (docker compose up -d)."
  local cid
  cid="$(docker compose -f "$COMPOSE_FILE" ps -q "$SERVICE")"
  [ -n "$cid" ] || fail "container for service '$SERVICE' is not running."
  docker compose -f "$COMPOSE_FILE" exec -T -e DB_PATH_IN_CONTAINER="$DB_PATH_IN_CONTAINER" "$SERVICE" node -e '
    const Database = require("better-sqlite3");
    const db = new Database(process.env.DB_PATH_IN_CONTAINER, { readonly: true });
    db.backup("/tmp/freeapi-backup.db")
      .then(() => { db.close(); console.log("backup-ok"); })
      .catch((e) => { console.error(e.message); process.exit(1); });
  ' >/dev/null || fail "in-container SQLite backup failed."
  docker cp "$cid:/tmp/freeapi-backup.db" "$out" >/dev/null || fail "could not copy the dump out of the container."
  docker compose -f "$COMPOSE_FILE" exec -T "$SERVICE" rm -f /tmp/freeapi-backup.db >/dev/null 2>&1 || true
}

build_archive() {
  local out="$1"
  local stage="$WORK/stage"
  mkdir -p "$stage/config" "$stage/data"

  log "dumping database (consistent snapshot)"
  dump_database "$stage/data/freeapi.db"

  local envf="${ENV_FILE:-$FREEAPI_DIR/.env}"
  if [ -f "$envf" ]; then
    cp "$envf" "$stage/config/.env"
    chmod 600 "$stage/config/.env"
  else
    log "WARNING: $envf not found; the backup will not carry ENCRYPTION_KEY"
  fi

  # Anything else the deployment keeps in the data volume (attachments, sidecars
  # from older versions). The live DB is skipped because the dump replaces it.
  local vol="${BACKUP_EXTRA_DIR:-}"
  if [ -n "$vol" ] && [ -d "$vol" ]; then
    tar cf - -C "$vol" --exclude='freeapi.db' --exclude='freeapi.db-wal' \
      --exclude='freeapi.db-shm' . 2>/dev/null | tar xf - -C "$stage/data" || true
  fi

  local commit="unknown"
  command -v git >/dev/null 2>&1 && git -C "$FREEAPI_DIR" rev-parse --short HEAD >/dev/null 2>&1 &&
    commit="$(git -C "$FREEAPI_DIR" rev-parse --short HEAD)"

  {
    echo "created=$STAMP"
    echo "host=$(hostname)"
    echo "app_commit=$commit"
    echo "db_sha256=$(sha256sum "$stage/data/freeapi.db" | cut -d' ' -f1)"
    echo "db_bytes=$(wc -c <"$stage/data/freeapi.db")"
  } >"$stage/MANIFEST.txt"

  tar czf "$out" -C "$stage" .
}

encrypt_archive() {
  local plain="$1" enc="$2"
  openssl enc -aes-256-cbc -pbkdf2 -iter 300000 -salt \
    -in "$plain" -out "$enc" -pass env:BACKUP_PASSPHRASE ||
    fail "encryption failed."
}

verify_archive() {
  # Proves the passphrase opens the file and the payload is a readable tar.
  local enc="$1"
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 300000 \
    -in "$enc" -out "$WORK/verify.tar.gz" -pass env:BACKUP_PASSPHRASE 2>/dev/null ||
    fail "integrity check failed: the archive cannot be decrypted with this passphrase."
  tar tzf "$WORK/verify.tar.gz" >"$WORK/verify.list" 2>/dev/null ||
    fail "integrity check failed: decrypted payload is not a valid tar.gz."
  grep -q './data/freeapi.db' "$WORK/verify.list" ||
    fail "integrity check failed: database missing from the archive."
  rm -f "$WORK/verify.tar.gz"
}

upload_dropbox() {
  local token="$1" file="$2" remote="$3"
  local arg
  arg="$(node -e 'console.log(JSON.stringify({path:process.argv[1],mode:"add",autorename:false,mute:true,strict_conflict:true}))' "$remote")"
  local resp
  resp="$(curl -sS --max-time 300 --fail-with-body -X POST "$DROPBOX_CONTENT_BASE/2/files/upload" \
    -H "Authorization: Bearer $token" \
    -H "Dropbox-API-Arg: $arg" \
    -H "Content-Type: application/octet-stream" \
    --data-binary @"$file")" || fail "Dropbox upload failed: $resp"
  local size
  size="$(printf '%s' "$resp" | node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{try{console.log(JSON.parse(r).size)}catch{}})')"
  [ -n "$size" ] || fail "Dropbox upload returned no metadata."
  [ "$size" = "$(wc -c <"$file")" ] || fail "Dropbox reports $size bytes, local file has $(wc -c <"$file")."
}

verify_remote() {
  local token="$1" remote="$2" expected="$3"
  local resp size
  resp="$(dropbox_api "$token" files/get_metadata "$(node -e 'console.log(JSON.stringify({path:process.argv[1]}))' "$remote")")"
  size="$(printf '%s' "$resp" | node -e 'let r="";process.stdin.on("data",c=>r+=c).on("end",()=>{try{console.log(JSON.parse(r).size)}catch{}})')"
  [ -n "$size" ] || fail "upload verification failed: $remote not found in Dropbox."
  [ "$size" = "$expected" ] || fail "upload verification failed: remote size $size != $expected."
}

ensure_remote_dir() {
  # create_folder_v2 is idempotent for us: an existing folder is not an error.
  local token="$1" dir="$2"
  dropbox_api "$token" files/create_folder_v2 \
    "$(node -e 'console.log(JSON.stringify({path:process.argv[1],autorename:false}))' "$dir")" >/dev/null 2>&1 || true
}

list_remote() {
  # list_remote <token> <dir> — prints entry names, one per line.
  local token="$1" dir="$2" resp
  resp="$(dropbox_api "$token" files/list_folder "$(node -e 'console.log(JSON.stringify({path:process.argv[1],recursive:false,include_deleted:false}))' "$dir")")"
  printf '%s' "$resp" | node -e '
    let r = ""; process.stdin.on("data", (c) => (r += c)).on("end", () => {
      try {
        for (const e of JSON.parse(r).entries || [])
          if (e[".tag"] === "file") console.log(e.name);
      } catch { /* nothing listed */ }
    });
  '
}

prune_remote() {
  local token="$1" dir="$2" keep="$3"
  local names
  names="$(list_remote "$token" "$dir" | grep -E '^freellmapi-[0-9]{8}-[0-9]{6}\.tar\.gz\.enc$' | sort)" || true
  [ -n "$names" ] || return 0
  local total
  total="$(printf '%s\n' "$names" | wc -l)"
  local excess=$((total - keep))
  [ "$excess" -gt 0 ] || return 0
  printf '%s\n' "$names" | head -n "$excess" | while IFS= read -r old; do
    dropbox_api "$token" files/delete_v2 "$(node -e 'console.log(JSON.stringify({path:process.argv[1]}))' "$dir/$old")" >/dev/null
    log "pruned old remote backup: $old"
  done
}

prune_local() {
  local dir="$1" keep="$2"
  [ -d "$dir" ] || return 0
  local names total excess
  names="$(find "$dir" -maxdepth 1 -type f -name 'freellmapi-*.tar.gz.enc' -printf '%f\n' | sort)"
  [ -n "$names" ] || return 0
  total="$(printf '%s\n' "$names" | wc -l)"
  excess=$((total - keep))
  [ "$excess" -gt 0 ] || return 0
  printf '%s\n' "$names" | head -n "$excess" | while IFS= read -r old; do
    rm -f "$dir/$old" "$dir/$old.sha256"
    log "pruned old local backup: $old"
  done
}

main() {
  require_tools
  check_passphrase
  mkdir -p "$BACKUP_LOCAL_DIR"
  chmod 700 "$BACKUP_LOCAL_DIR"

  log "building archive"
  build_archive "$WORK/$NAME.plain.tar.gz"
  encrypt_archive "$WORK/$NAME.plain.tar.gz" "$WORK/$NAME"
  verify_archive "$WORK/$NAME"
  log "archive verified (decrypts and contains data/freeapi.db)"

  local sum
  sum="$(sha256sum "$WORK/$NAME" | cut -d' ' -f1)"
  printf '%s  %s\n' "$sum" "$NAME" >"$WORK/$NAME.sha256"

  cp "$WORK/$NAME" "$BACKUP_LOCAL_DIR/$NAME"
  cp "$WORK/$NAME.sha256" "$BACKUP_LOCAL_DIR/$NAME.sha256"
  # The archive carries config/.env, so its ENCRYPTION_KEY is only as safe as
  # the passphrase. Keep the local copies owner-only (the directory is 700).
  chmod 600 "$BACKUP_LOCAL_DIR/$NAME" "$BACKUP_LOCAL_DIR/$NAME.sha256"
  log "local copy: $BACKUP_LOCAL_DIR/$NAME"

  if [ "$DRY_RUN" = "1" ]; then
    log "dry run: skipping upload"
    return 0
  fi

  if dropbox_enabled; then
    log "refreshing Dropbox token"
    local token
    token="$(dropbox_token)"
    ensure_remote_dir "$token" "$DROPBOX_BACKUP_DIR"
    ensure_remote_dir "$token" "$DROPBOX_BACKUP_DIR/daily"
    [ "$WEEKLY" = "1" ] && ensure_remote_dir "$token" "$DROPBOX_BACKUP_DIR/weekly"
    upload_dropbox "$token" "$WORK/$NAME" "$DROPBOX_BACKUP_DIR/daily/$NAME"
    upload_dropbox "$token" "$WORK/$NAME.sha256" "$DROPBOX_BACKUP_DIR/daily/$NAME.sha256"
    verify_remote "$token" "$DROPBOX_BACKUP_DIR/daily/$NAME" "$(wc -c <"$WORK/$NAME")"
    log "uploaded and verified: $DROPBOX_BACKUP_DIR/daily/$NAME"

    if [ "$WEEKLY" = "1" ]; then
      dropbox_api "$token" files/copy_v2 "$(node -e 'console.log(JSON.stringify({from_path:process.argv[1],to_path:process.argv[2],autorename:false}))' \
        "$DROPBOX_BACKUP_DIR/daily/$NAME" "$DROPBOX_BACKUP_DIR/weekly/$NAME")" >/dev/null ||
        fail "weekly copy failed."
      upload_dropbox "$token" "$WORK/$NAME.sha256" "$DROPBOX_BACKUP_DIR/weekly/$NAME.sha256"
      log "weekly copy: $DROPBOX_BACKUP_DIR/weekly/$NAME"
      prune_remote "$token" "$DROPBOX_BACKUP_DIR/weekly" "$BACKUP_KEEP_WEEKLY"
    fi
    prune_remote "$token" "$DROPBOX_BACKUP_DIR/daily" "$BACKUP_KEEP_DAILY"
  else
    log "Dropbox is not configured; keeping local copies only"
    if [ "$WEEKLY" = "1" ]; then
      mkdir -p "$BACKUP_LOCAL_DIR/weekly"
      cp "$WORK/$NAME" "$BACKUP_LOCAL_DIR/weekly/$NAME"
      chmod 600 "$BACKUP_LOCAL_DIR/weekly/$NAME"
      prune_local "$BACKUP_LOCAL_DIR/weekly" "$BACKUP_KEEP_WEEKLY"
    fi
    prune_local "$BACKUP_LOCAL_DIR" "$BACKUP_KEEP_DAILY"
  fi
  log "done"
}

main "$@"
