#!/usr/bin/env bash
# Smoke test for the Altare image variant.
#
# Verifies the parts of the contract that only exist inside the image: the image
# user is the unprivileged node user, no setpriv/gosu binary is installed, /data
# is writable without chown, the server answers /api/ping, /v1/models enforces
# authentication, the installation survives a container restart, and a
# root-owned volume produces an actionable failure instead of a silent root
# fallback.
#
# Usage: scripts/altare-docker-smoke.sh [image]
#   DOCKER="sudo docker" scripts/altare-docker-smoke.sh freellmapi:altare-smoke
set -euo pipefail

IMAGE="${1:-ghcr.io/ferdoussss/freellmapi:altare}"
DOCKER="${DOCKER:-docker}"
PORT=""

log() { printf 'altare-smoke: %s\n' "$*"; }
fail() { printf 'altare-smoke: FAIL: %s\n' "$*" >&2; exit 1; }

cleanup() {
  for container in ${CONTAINERS:-}; do
    $DOCKER rm -f "$container" >/dev/null 2>&1 || true
  done
  for volume in ${VOLUMES:-}; do
    $DOCKER volume rm -f "$volume" >/dev/null 2>&1 || true
  done
}
trap cleanup EXIT
CONTAINERS=""
VOLUMES=""

new_volume() {
  local name="freellmapi-altare-smoke-$1-$$"
  $DOCKER volume create "$name" >/dev/null
  VOLUMES="$VOLUMES $name"
  printf '%s' "$name"
}

wait_for_ping() {
  local port="$1"
  local container="$2"
  local deadline=$((SECONDS + 90))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if [ "$($DOCKER inspect -f '{{.State.Running}}' "$container")" != "true" ]; then
      $DOCKER logs "$container" >&2 || true
      fail "container stopped before answering /api/ping"
    fi
    if curl -fsS "http://127.0.0.1:${port}/api/ping" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  $DOCKER logs "$container" >&2 || true
  fail "no /api/ping response on port ${port} within 90s"
}

# Read the unified proxy key straight from the SQLite file in the volume, as the
# node user does inside the container.
read_unified_key() {
  local container="$1"
  $DOCKER exec "$container" node -e 'const { createRequire } = require("node:module"); const load = createRequire("/app/server/package.json"); const Database = load("better-sqlite3"); const db = new Database("/data/freeapi.db", { readonly: true }); process.stdout.write(String(db.prepare("SELECT value FROM settings WHERE key = ?").get("unified_api_key").value)); db.close();'
}

log "inspecting ${IMAGE}"
config="$($DOCKER image inspect "$IMAGE" --format '{{.Config.User}}|{{json .Config.Env}}|{{json .Config.ExposedPorts}}')" \
  || fail "image ${IMAGE} is not available locally; build or pull it first"
image_user="${config%%|*}"
env_json="$(printf '%s' "$config" | cut -d'|' -f2)"
ports_json="$(printf '%s' "$config" | cut -d'|' -f3)"

case "$image_user" in
  node|1000|1000:1000) ;;
  *) fail "image user is '${image_user}', expected the unprivileged node user (node / 1000)" ;;
esac
for expected in 'FREEAPI_DB_PATH=/data/freeapi.db' 'PORT=3001' 'HOST=0.0.0.0' 'NODE_ENV=production'; do
  printf '%s' "$env_json" | grep -qF "$expected" || fail "missing image environment ${expected}"
done
printf '%s' "$ports_json" | grep -qF '3001/tcp' || fail "port 3001 is not exposed"

log "checking for privilege-switching helpers"
helpers="$($DOCKER run --rm --entrypoint sh "$IMAGE" -c 'command -v setpriv || true; command -v su || true; command -v gosu || true; command -v sudo || true' 2>/dev/null || true)"
[ -z "$helpers" ] || fail "image ships a privilege helper: ${helpers}"
$DOCKER run --rm --entrypoint sh "$IMAGE" -c 'test -x /usr/local/bin/docker-entrypoint.altare.sh' \
  || fail "Altare entrypoint is missing from the image"

volume="$(new_volume data)"
key="$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')"
log "starting container on a fresh volume"
# A fixed host port survives `docker restart`; an ephemeral `-p 127.0.0.1::3001`
# gets a new mapping on every restart.
PORT="$(node -e 'const server = require("net").createServer(); server.listen(0, "127.0.0.1", () => { console.log(server.address().port); server.close(); });')"
container="$($DOCKER run -d --name "freellmapi-altare-smoke-$$" \
  -p "127.0.0.1:${PORT}:3001" \
  -v "${volume}:/data" \
  -e "ENCRYPTION_KEY=${key}" \
  -e "PORT=3001" \
  -e "HOST_BIND=0.0.0.0" \
  "$IMAGE")"
CONTAINERS="$CONTAINERS $container"

wait_for_ping "$PORT" "$container"

uid="$($DOCKER exec "$container" id -u)"
[ "$uid" = "1000" ] || fail "server runs as uid ${uid}, expected 1000"
$DOCKER exec "$container" test -w /data || fail "/data is not writable by the runtime user"
$DOCKER exec "$container" test -f /data/freeapi.db || fail "SQLite database was not created in /data"
log "running as uid ${uid} with a writable /data and a database in it"

ping_status="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/api/ping")"
[ "$ping_status" = "200" ] || fail "GET /api/ping returned ${ping_status}"

models_status="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/v1/models")"
[ "$models_status" = "401" ] || fail "GET /v1/models without a key returned ${models_status}, expected 401"

api_key="$(read_unified_key "$container")"
[ -n "$api_key" ] || fail "no unified API key was persisted"
models_auth_status="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${api_key}" "http://127.0.0.1:${PORT}/v1/models")"
[ "$models_auth_status" = "200" ] || fail "authenticated GET /v1/models returned ${models_auth_status}"

log "waiting for the image healthcheck"
deadline=$((SECONDS + 90))
while [ "$SECONDS" -lt "$deadline" ]; do
  health="$($DOCKER inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$container")"
  case "$health" in
    healthy) break ;;
    unhealthy) fail "container healthcheck reported unhealthy" ;;
  esac
  sleep 2
done
[ "${health:-}" = "healthy" ] || fail "container did not become healthy (last status: ${health:-unknown})"

log "restarting the container to prove persistence"
$DOCKER restart "$container" >/dev/null
wait_for_ping "$PORT" "$container"
after_restart_key="$(read_unified_key "$container")"
[ "$after_restart_key" = "$api_key" ] || fail "the unified API key changed across a restart"
$DOCKER exec "$container" test -f /data/freeapi.db || fail "the database disappeared across a restart"
log "database, key and API survive a restart"

log "checking that a root-owned /data fails loudly instead of running as root"
# A tmpfs mount is root-owned and 0755, which is how a platform that cannot set
# volume ownership presents /data. `timeout` turns an unexpected (wrong) start
# into a failure instead of a hung smoke test.
set +e
output="$(timeout 60 $DOCKER run --rm --tmpfs /data:rw,mode=0755 -e "ENCRYPTION_KEY=${key}" "$IMAGE" 2>&1)"
status=$?
set -e
[ "$status" -ne 0 ] || fail "startup succeeded on a root-owned /data; it must not fall back to root"
[ "$status" -ne 124 ] || fail "startup hung on a root-owned /data instead of failing fast"
printf '%s' "$output" | grep -q 'not writable by uid=1000' \
  || fail "root-owned /data failure lacks the actionable permission message: ${output}"

log "checking startup with all capabilities dropped (Altare's restriction)"
# Altare denies the setresgid that the production image's setpriv needs. Running
# with no capabilities and no-new-privileges is the closest local equivalent;
# the variant must come up without any of them.
cap_volume="$(new_volume nocaps)"
cap_port="$(node -e 'const server = require("net").createServer(); server.listen(0, "127.0.0.1", () => { console.log(server.address().port); server.close(); });')"
cap_container="$($DOCKER run -d --name "freellmapi-altare-smoke-nocaps-$$" \
  --cap-drop=ALL \
  --security-opt=no-new-privileges \
  -p "127.0.0.1:${cap_port}:3001" \
  -v "${cap_volume}:/data" \
  -e "ENCRYPTION_KEY=${key}" \
  -e "PORT=3001" \
  -e "HOST_BIND=0.0.0.0" \
  "$IMAGE")"
CONTAINERS="$CONTAINERS $cap_container"
wait_for_ping "$cap_port" "$cap_container"
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${cap_port}/api/ping")" = "200" ] \
  || fail "GET /api/ping failed with all capabilities dropped"
$DOCKER exec "$cap_container" id -u | grep -qx 1000 || fail "capability-dropped container is not running as uid 1000"

log "checking that an explicit root override is refused"
set +e
output="$(timeout 60 $DOCKER run --rm --user 0 -v "${volume}:/data" -e "ENCRYPTION_KEY=${key}" "$IMAGE" 2>&1)"
status=$?
set -e
[ "$status" -ne 0 ] || fail "container started as root; the Altare variant must refuse uid 0"
[ "$status" -ne 124 ] || fail "startup hung as root instead of refusing"
printf '%s' "$output" | grep -q 'refusing to start as root' \
  || fail "explicit-root failure lacks the refusal message: ${output}"

log "all checks passed for ${IMAGE}"
$DOCKER image inspect "$IMAGE" --format 'image id: {{.Id}}' || true
$DOCKER image inspect "$IMAGE" --format 'repo digests: {{json .RepoDigests}}' || true
