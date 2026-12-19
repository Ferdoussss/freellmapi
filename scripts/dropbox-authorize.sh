#!/usr/bin/env bash
# One-time Dropbox authorization for the backup scripts.
#
#   ./scripts/dropbox-authorize.sh          # first-time setup, writes the env file
#   ./scripts/dropbox-authorize.sh --check  # verify the stored credentials
#
# Prompts are hidden and nothing secret is printed or passed on the command
# line. The result lands in ~/.config/freellmapi/backup.env with mode 600.
# You need a Dropbox app (free, no card): see DROPBOX_BACKUP_GUIDE.md.

set -euo pipefail

BACKUP_ENV_FILE="${BACKUP_ENV_FILE:-$HOME/.config/freellmapi/backup.env}"
DROPBOX_API_BASE="${DROPBOX_API_BASE:-https://api.dropboxapi.com}"
DROPBOX_BACKUP_DIR="${DROPBOX_BACKUP_DIR:-/Apps/FreeLLMAPI-Backups}"

log() { printf '%s\n' "$*"; }
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

json_field() {
  node -e '
    let r = ""; process.stdin.on("data", c => r += c).on("end", () => {
      try { const v = JSON.parse(r)[process.argv[1]]; if (v) console.log(v); } catch {}
    });' "$1"
}

check() {
  [ -f "$BACKUP_ENV_FILE" ] || fail "no $BACKUP_ENV_FILE yet; run without --check first."
  # shellcheck disable=SC1090
  . "$BACKUP_ENV_FILE"
  local resp token
  resp="$(curl -sS --max-time 30 -X POST "$DROPBOX_API_BASE/oauth2/token" \
    --data-urlencode "grant_type=refresh_token" \
    --data-urlencode "refresh_token=$DROPBOX_REFRESH_TOKEN" \
    --data-urlencode "client_id=$DROPBOX_APP_KEY" \
    --data-urlencode "client_secret=$DROPBOX_APP_SECRET")"
  token="$(printf '%s' "$resp" | json_field access_token)"
  [ -n "$token" ] || fail "Dropbox rejected the stored credentials: $(printf '%s' "$resp" | head -c 200)"
  local meta
  meta="$(curl -sS --max-time 30 -X POST "$DROPBOX_API_BASE/2/files/get_metadata" \
    -H "Authorization: Bearer $token" -H "Content-Type: application/json" \
    -d "$(node -e 'console.log(JSON.stringify({path:process.argv[1]}))' "$DROPBOX_BACKUP_DIR")")"
  printf '%s' "$meta" | grep -q '"path_display"' &&
    log "OK: credentials work and $DROPBOX_BACKUP_DIR exists." ||
    log "OK: credentials work. $DROPBOX_BACKUP_DIR does not exist yet; the backup script creates it."
  log "Encryption passphrase in the file: $([ -n "${BACKUP_PASSPHRASE:-}" ] && echo yes || echo no)"
}

setup() {
  log "Dropbox app credentials come from https://www.dropbox.com/developers/apps"
  log "(Permissions tab: files.content.write, files.content.read, files.metadata.read)"
  printf 'App key: '; read -r APP_KEY
  printf 'App secret (hidden): '; read -rs APP_SECRET; echo
  [ -n "$APP_KEY" ] && [ -n "$APP_SECRET" ] || fail "app key and secret are required."

  local url="https://www.dropbox.com/oauth2/authorize?client_id=$APP_KEY&response_type=code&token_access_type=offline"
  log ""
  log "Open this URL, sign in, click Allow, and copy the code it shows:"
  log "$url"
  log ""
  printf 'Authorization code: '; read -r AUTH_CODE
  [ -n "$AUTH_CODE" ] || fail "authorization code is required."

  local resp refresh
  resp="$(curl -sS --max-time 30 -X POST "$DROPBOX_API_BASE/oauth2/token" \
    --data-urlencode "code=$AUTH_CODE" \
    --data-urlencode "grant_type=authorization_code" \
    --data-urlencode "client_id=$APP_KEY" \
    --data-urlencode "client_secret=$APP_SECRET")"
  refresh="$(printf '%s' "$resp" | json_field refresh_token)"
  [ -n "$refresh" ] || fail "Dropbox did not return a refresh token. Make sure token_access_type=offline was used."

  printf 'Backup passphrase (hidden, 16+ chars): '; read -rs PASS1; echo
  printf 'Repeat passphrase: '; read -rs PASS2; echo
  [ "$PASS1" = "$PASS2" ] || fail "passphrases do not match."
  [ "${#PASS1}" -ge 16 ] || fail "passphrase must be at least 16 characters."

  mkdir -p "$(dirname "$BACKUP_ENV_FILE")"
  chmod 700 "$(dirname "$BACKUP_ENV_FILE")"
  umask 077
  cat >"$BACKUP_ENV_FILE" <<EOF
# FreeLLMAPI backup credentials. Never commit this file.
export DROPBOX_APP_KEY='$APP_KEY'
export DROPBOX_APP_SECRET='$APP_SECRET'
export DROPBOX_REFRESH_TOKEN='$refresh'
export DROPBOX_BACKUP_DIR='$DROPBOX_BACKUP_DIR'
export BACKUP_PASSPHRASE='$PASS1'
EOF
  chmod 600 "$BACKUP_ENV_FILE"
  log ""
  log "Saved to $BACKUP_ENV_FILE (mode 600)."
  log "Store the passphrase in your password manager as well: without it the"
  log "Dropbox copies cannot be decrypted."
}

case "${1:-}" in
  --check) check ;;
  "") setup ;;
  *) fail "unknown option: $1" ;;
esac
