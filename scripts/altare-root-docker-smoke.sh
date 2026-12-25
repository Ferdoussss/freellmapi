#!/usr/bin/env bash
# Smoke test for the experimental `altare-root` image variant.
#
# Verifies the contract that only exists inside the image: the runtime user is
# root (uid 0) by design, no setpriv/su/gosu/sudo/chown binary is installed, a
# root-owned /data is writable with no chown, the server answers /api/ping,
# /v1/models enforces authentication, chat and streaming work through the real
# router, backups and restores stay inside the volume, everything survives a
# container restart with the same encryption key and API key, and the image
# still starts with every capability dropped. A volume owned by another user
# must fail loudly instead of being "repaired".
#
# Usage: scripts/altare-root-docker-smoke.sh [image]
#   DOCKER="sudo docker" scripts/altare-root-docker-smoke.sh freellmapi:altare-root-smoke
set -euo pipefail

IMAGE="${1:-ghcr.io/ferdoussss/freellmapi:altare-root-experimental}"
DOCKER="${DOCKER:-docker}"
PORT=""
MOCK_PORT=9999

log() { printf 'altare-root-smoke: %s\n' "$*"; }
fail() { printf 'altare-root-smoke: FAIL: %s\n' "$*" >&2; exit 1; }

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

# The caller registers the name: a command substitution runs this in a
# subshell, so a VOLUMES assignment here would never reach the cleanup trap.
new_volume() {
  local name="freellmapi-altare-root-smoke-$1-$$"
  $DOCKER volume create "$name" >/dev/null
  printf '%s' "$name"
}

free_port() {
  node -e 'const server = require("net").createServer(); server.listen(0, "127.0.0.1", () => { console.log(server.address().port); server.close(); });'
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

# Read the unified proxy key straight from the SQLite file in the volume.
read_unified_key() {
  local container="$1"
  $DOCKER exec "$container" node -e 'const { createRequire } = require("node:module"); const load = createRequire("/app/server/package.json"); const Database = load("better-sqlite3"); const db = new Database("/data/freeapi.db", { readonly: true }); process.stdout.write(String(db.prepare("SELECT value FROM settings WHERE key = ?").get("unified_api_key").value)); db.close();'
}

# A provider double that runs inside the container, so chat and streaming go
# through the real router without needing host networking.
write_mock() {
  local target="$1"
  cat > "$target" <<'MOCK'
const http = require('node:http');
const MODEL = 'smoke-model';
const server = http.createServer((req, res) => {
  let body = '';
  req.on('data', (chunk) => { body += chunk; });
  req.on('end', () => {
    const url = req.url || '';
    if (req.method === 'GET' && url.includes('/models')) {
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({ data: [{ id: MODEL, object: 'model', owned_by: 'smoke' }] }));
      return;
    }
    if (req.method === 'POST' && url.includes('/chat/completions')) {
      const parsed = JSON.parse(body || '{}');
      if (parsed.stream) {
        res.writeHead(200, { 'Content-Type': 'text/event-stream', 'Cache-Control': 'no-cache' });
        const chunk = (delta, finish) => `data: ${JSON.stringify({
          id: 'chatcmpl-smoke', object: 'chat.completion.chunk', created: 1700000000, model: MODEL,
          choices: [{ index: 0, delta, finish_reason: finish }],
        })}\n\n`;
        res.write(chunk({ role: 'assistant', content: 'smoke-' }, null));
        res.write(chunk({ content: 'stream' }, null));
        res.write(chunk({}, 'stop'));
        res.write('data: [DONE]\n\n');
        res.end();
        return;
      }
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify({
        id: 'chatcmpl-smoke', object: 'chat.completion', created: 1700000000, model: MODEL,
        choices: [{ index: 0, message: { role: 'assistant', content: 'smoke-pong' }, finish_reason: 'stop' }],
        usage: { prompt_tokens: 5, completion_tokens: 2, total_tokens: 7 },
      }));
      return;
    }
    res.writeHead(404, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ error: { message: `unexpected ${req.method} ${url}` } }));
  });
});
server.listen(Number(process.env.MOCK_PORT || 9999), '127.0.0.1');
MOCK
}

log "inspecting ${IMAGE}"
config="$($DOCKER image inspect "$IMAGE" --format '{{.Config.User}}|{{json .Config.Env}}|{{json .Config.ExposedPorts}}')" \
  || fail "image ${IMAGE} is not available locally; build or pull it first"
image_user="${config%%|*}"
env_json="$(printf '%s' "$config" | cut -d'|' -f2)"
ports_json="$(printf '%s' "$config" | cut -d'|' -f3)"

case "$image_user" in
  ''|root|0|0:0) ;;
  *) fail "image user is '${image_user}', expected root (uid 0) for this experimental variant" ;;
esac
for expected in 'FREEAPI_DB_PATH=/data/freeapi.db' 'PORT=3001' 'HOST=0.0.0.0' 'NODE_ENV=production'; do
  printf '%s' "$env_json" | grep -qF "$expected" || fail "missing image environment ${expected}"
done
printf '%s' "$ports_json" | grep -qF '3001/tcp' || fail "port 3001 is not exposed"

log "checking that no privilege-switching or chown binary is installed"
helpers="$($DOCKER run --rm --entrypoint sh "$IMAGE" -c 'command -v setpriv || true; command -v su || true; command -v gosu || true; command -v sudo || true; command -v chown || true' 2>/dev/null || true)"
[ -z "$helpers" ] || fail "image ships a privilege or ownership helper: ${helpers}"
$DOCKER run --rm --entrypoint sh "$IMAGE" -c 'test -x /usr/local/bin/docker-entrypoint.altare-root.sh' \
  || fail "root entrypoint is missing from the image"
$DOCKER run --rm --entrypoint sh "$IMAGE" -c 'test "$(id -u)" = 0' \
  || fail "image does not start as uid 0"

key="$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')"
admin_email="smoke@example.com"
admin_password="smoke-test-password"
config_json="{\"admin\":{\"email\":\"${admin_email}\",\"password\":\"${admin_password}\"},\"customProviders\":[{\"label\":\"smoke-mock\",\"baseUrl\":\"http://127.0.0.1:${MOCK_PORT}/v1\",\"apiKey\":\"sk-smoke\",\"models\":[\"smoke-model\"]}]}"

volume="$(new_volume data)"
VOLUMES="$VOLUMES $volume"
log "starting container on a fresh root-owned volume"
PORT="$(free_port)"
container="$($DOCKER run -d --name "freellmapi-altare-root-smoke-$$" \
  -p "127.0.0.1:${PORT}:3001" \
  -v "${volume}:/data" \
  -e "ENCRYPTION_KEY=${key}" \
  -e "PORT=3001" \
  -e "HOST_BIND=0.0.0.0" \
  -e "FREEAPI_CONFIG_JSON=${config_json}" \
  -e "CATALOG_SYNC_DISABLED=1" \
  -e "COOLDOWN_PROBE_DISABLED=1" \
  -e "HEALTH_CHECK_INTERVAL_MS=3600000" \
  "$IMAGE")"
CONTAINERS="$CONTAINERS $container"

wait_for_ping "$PORT" "$container"

uid="$($DOCKER exec "$container" id -u)"
[ "$uid" = "0" ] || fail "server runs as uid ${uid}, expected 0"
data_owner="$($DOCKER exec "$container" stat -c '%u:%g' /data)"
[ "$data_owner" = "0:0" ] || fail "/data owner changed to ${data_owner}; the image must never chown the volume"
$DOCKER exec "$container" test -w /data || fail "/data is not writable by the runtime user"
$DOCKER exec "$container" test -f /data/freeapi.db || fail "SQLite database was not created in /data"
db_mode="$($DOCKER exec "$container" stat -c '%a' /data/freeapi.db)"
[ "$db_mode" = "600" ] || fail "database mode is ${db_mode}, expected 600 (umask 077)"
log "running as uid 0 on a root-owned /data with a database in it, no chown performed"

ping_status="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/api/ping")"
[ "$ping_status" = "200" ] || fail "GET /api/ping returned ${ping_status}"

models_status="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/v1/models")"
[ "$models_status" = "401" ] || fail "GET /v1/models without a key returned ${models_status}, expected 401"

api_key="$(read_unified_key "$container")"
[ -n "$api_key" ] || fail "no unified API key was persisted"
models_auth_status="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${api_key}" "http://127.0.0.1:${PORT}/v1/models")"
[ "$models_auth_status" = "200" ] || fail "authenticated GET /v1/models returned ${models_auth_status}"

log "checking chat completion and streaming through the real router"
mock_file="$(mktemp)"
write_mock "$mock_file"
$DOCKER cp "$mock_file" "$container:/tmp/smoke-mock.cjs" >/dev/null
rm -f "$mock_file"
$DOCKER exec -d "$container" env "MOCK_PORT=${MOCK_PORT}" node /tmp/smoke-mock.cjs
mock_ready=""
for _ in $(seq 1 30); do
  if $DOCKER exec "$container" node -e "fetch('http://127.0.0.1:${MOCK_PORT}/v1/models').then((r) => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))" >/dev/null 2>&1; then
    mock_ready=1
    break
  fi
  sleep 1
done
[ -n "$mock_ready" ] || fail "the in-container provider double never started"

completion="$(curl -sS -X POST "http://127.0.0.1:${PORT}/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${api_key}" \
  -d '{"model":"smoke-model","messages":[{"role":"user","content":"ping"}]}')"
printf '%s' "$completion" | grep -q 'smoke-pong' || fail "chat completion did not reach the provider double: ${completion}"

stream="$(curl -sS -N -X POST "http://127.0.0.1:${PORT}/v1/chat/completions" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${api_key}" \
  -d '{"model":"smoke-model","stream":true,"messages":[{"role":"user","content":"ping"}]}')"
printf '%s' "$stream" | grep -q 'data: ' || fail "streaming response carried no SSE frames: ${stream}"
printf '%s' "$stream" | grep -q '\[DONE\]' || fail "streaming response did not terminate with [DONE]: ${stream}"
log "chat completion and streaming work"

log "checking backup and restore inside /data"
login="$(curl -sS -X POST "http://127.0.0.1:${PORT}/api/auth/login" \
  -H "Content-Type: application/json" \
  -d "{\"email\":\"${admin_email}\",\"password\":\"${admin_password}\"}")"
token="$(printf '%s' "$login" | node -e 'let raw = ""; process.stdin.on("data", (c) => { raw += c; }); process.stdin.on("end", () => { try { process.stdout.write(String(JSON.parse(raw).token || "")); } catch { process.stdout.write(""); } });')"
[ -n "$token" ] || fail "dashboard login failed: ${login}"

created="$(curl -sS -X POST "http://127.0.0.1:${PORT}/api/backups" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${token}" \
  -d '{}')"
backup_file="$(printf '%s' "$created" | node -e 'let raw = ""; process.stdin.on("data", (c) => { raw += c; }); process.stdin.on("end", () => { try { const b = JSON.parse(raw).backup || {}; process.stdout.write(`${b.id || ""}\t${b.filename || ""}`); } catch { process.stdout.write("\t"); } });')"
backup_id="${backup_file%%$'\t'*}"
backup_name="${backup_file##*$'\t'}"
[ -n "$backup_id" ] || fail "backup was not created: ${created}"
$DOCKER exec "$container" test -f "/data/backups/${backup_name}" || fail "backup ${backup_name} is not inside /data/backups"

restore_status="$(curl -s -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${PORT}/api/backups/${backup_id}/restore" -H "Authorization: Bearer ${token}")"
[ "$restore_status" = "200" ] || fail "restore returned ${restore_status}"
log "backup and restore work inside the volume"

log "waiting for the image healthcheck"
health=""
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
[ "$($DOCKER exec "$container" stat -c '%u:%g' /data/freeapi.db)" = "0:0" ] || fail "the database ownership changed across a restart"
log "database, key and API survive a restart"

log "checking startup with all capabilities dropped (Altare's restriction)"
cap_volume="$(new_volume nocaps)"
VOLUMES="$VOLUMES $cap_volume"
cap_port="$(free_port)"
cap_container="$($DOCKER run -d --name "freellmapi-altare-root-smoke-nocaps-$$" \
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
$DOCKER exec "$cap_container" id -u | grep -qx 0 || fail "capability-dropped container is not running as uid 0"
$DOCKER exec "$cap_container" test -f /data/freeapi.db || fail "no database was created with all capabilities dropped"
log "root startup works with every capability dropped"

log "checking that a volume owned by another user fails loudly"
set +e
output="$(timeout 60 $DOCKER run --rm --cap-drop=ALL --tmpfs /data:rw,mode=0700,uid=1000,gid=1000 \
  -e "ENCRYPTION_KEY=${key}" "$IMAGE" 2>&1)"
status=$?
set -e
[ "$status" -ne 0 ] || fail "startup succeeded on a uid 1000 volume; it must not chown or bypass permissions"
[ "$status" -ne 124 ] || fail "startup hung on a uid 1000 volume instead of failing fast"
printf '%s' "$output" | grep -q 'not writable by uid=0' \
  || fail "uid 1000 volume failure lacks the actionable permission message: ${output}"
printf '%s' "$output" | grep -q 'CAP_DAC_OVERRIDE' \
  || fail "uid 1000 volume failure does not explain the capability requirement: ${output}"
printf '%s' "$output" | grep -q 'Do not delete the database' \
  || fail "uid 1000 volume failure does not warn about data loss: ${output}"

log "all checks passed for ${IMAGE}"
$DOCKER image inspect "$IMAGE" --format 'image id: {{.Id}}' || true
$DOCKER image inspect "$IMAGE" --format 'repo digests: {{json .RepoDigests}}' || true
