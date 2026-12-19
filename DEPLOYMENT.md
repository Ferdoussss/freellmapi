# Deployment guide

This is the fork's production guide. For a free, phone-only setup see
[FREE_DEPLOYMENT.md](FREE_DEPLOYMENT.md); for backups and recovery see
[DROPBOX_BACKUP_GUIDE.md](DROPBOX_BACKUP_GUIDE.md) and
[RESTORE_GUIDE.md](RESTORE_GUIDE.md). It assumes Docker Compose, one machine you
control, and a single user. Upstream's reference material lives in
[docs/en/install/01-install.md](docs/en/install/01-install.md) and
[docs/en/env/01-variables.md](docs/en/env/01-variables.md); this file only covers
what you need to run it reliably and reach it safely.

## What you need

| Path | Hardware | Cost | Best for |
|---|---|---|---|
| Home machine | Raspberry Pi 4/5 (4 GB+), mini PC, NAS, or an old laptop with Docker | $0 if you own it | Always-on home use, iPhone on the same network or via Tailscale |
| Free cloud VM | Oracle Cloud Always Free ARM instance | $0 within limits (card for identity verification, see below) | Access from anywhere without keeping hardware at home |
| Paid VPS | Any $4–6/month VPS | Not free | Only if the free options do not fit |

The app is a single Node process with SQLite. It needs about 300 MB of RAM and
well under 1 GB of disk; the 24 GB/200 GB free Oracle shapes are far more than
enough.

## 1. Get the code and the encryption key

```bash
git clone https://github.com/Ferdoussss/freellmapi.git
cd freellmapi

# 32 random bytes, hex encoded. This key encrypts provider keys at rest.
# Store it in a password manager NOW: without it the stored provider keys
# cannot be decrypted and must be re-entered.
ENCRYPTION_KEY="$(openssl rand -hex 32)"

cat > .env <<EOF
ENCRYPTION_KEY=$ENCRYPTION_KEY
PORT=3001
FREELMAPI_IMAGE=ghcr.io/ferdoussss/freellmapi:main
EOF

chmod 600 .env
```

`FREELMAPI_IMAGE` is optional. Without it the compose file uses upstream's
`:latest`; the fork publishes `:main` and `:sha-<commit>`, never `:latest`.

Never commit `.env`. It is already in `.gitignore`, along with `*.db`,
`server/data/`, and `.encryption-key`.

## 2. Start it

```bash
docker compose up -d
docker compose ps
docker compose logs -f freellmapi
```

Open `http://127.0.0.1:3001` **on the machine itself** and create the dashboard
account. Because the port is published on loopback only, the sign-up form does
not ask for a code.

If you reach it from another device, from a reverse proxy, or with
`HOST_BIND=0.0.0.0`, the form asks for a one-time code printed in the log:

```bash
docker compose logs freellmapi | grep "First-run setup code"
```

That gate exists so a stranger cannot claim a fresh install. It disappears once
the first account exists.

## 3. Configure it

1. **Keys** — add provider API keys for the free tiers you have. Seven providers
   work with no key at all, so the router is useful immediately.
2. **Models** — pick a routing strategy, or drag models in Manual mode to set the
   fallback order.
3. **Keys → Unified API key** — copy it. This is the only credential client apps
   need. It is never written to logs.

The API is OpenAI-compatible at `/v1`:

```bash
curl http://127.0.0.1:3001/v1/chat/completions \
  -H "Authorization: Bearer freellmapi-..." \
  -H "Content-Type: application/json" \
  -d '{"model":"auto","messages":[{"role":"user","content":"hello"}]}'
```

## 4. Persistence: what must survive

| Data | Where it lives | Survives restart | Survives `docker compose down` | Survives `down -v` |
|---|---|---|---|---|
| SQLite DB (accounts, provider keys, analytics) | named volume `freellmapi-data` → `/app/server/data` | yes | yes | **no** |
| `ENCRYPTION_KEY` | `.env` on the host | yes | yes | yes |
| Certificates (Caddy override) | volumes `caddy-data`, `caddy-config` | yes | yes | **no** |

Rules:

- Use `docker compose down`, never `docker compose down -v`.
- Keep `.env` outside any cleanup script and back it up with the database.
- `docker compose pull && docker compose up -d` keeps both volumes.
- A container filesystem without a volume is not persistence. If you deploy on a
  PaaS, mount persistent storage at `/app/server/data`; the Dockerfile
  deliberately does not declare a `VOLUME`, so an unmounted deploy starts empty
  on every release.

Prefer a host directory you can see and back up? Replace the named volume with a
bind mount in an override file:

```yaml
services:
  freellmapi:
    volumes:
      - /srv/freellmapi/data:/app/server/data
```

The entrypoint fixes ownership on start, so a root-owned directory is fine.

## 5. HTTPS

The dashboard must not be exposed over plain HTTP to the internet. Pick one:

### a) Caddy with automatic certificates (public domain)

Requires a domain whose DNS points at the host, and inbound 80/443.

```bash
echo 'FREELMAPI_DOMAIN=llm.example.com' >> .env
docker compose -f docker-compose.yml -f docker-compose.caddy.yml up -d
```

Caddy fetches and renews the certificate, adds HSTS, streams responses
unbuffered, and proxies to the app over the compose network. Only 80/443 are
public; the app stays on loopback. `TRUST_PROXY=1` is set by the override so the
app sees real client IPs.

For a LAN-only name (`llm.home.arpa`), Caddy uses its internal CA instead; import
its root certificate on the devices that need it, or use option (b).

### b) Tailscale (no domain, no open ports)

Install Tailscale on the host and on the iPhone, same tailnet. Then publish the
app on the tailnet address only:

```bash
# in .env
HOST_BIND=100.x.y.z        # the host's Tailscale IP
```

`http://100.x.y.z:3001` works from any device in the tailnet, encrypted by
WireGuard. For a real HTTPS URL with a `*.ts.net` certificate, enable HTTPS
certificates in the Tailscale admin console and put `tailscale serve` in front of
`127.0.0.1:3001`. Confirm current Funnel/serve availability on your plan before
relying on it for public access.

### c) Cloudflare Tunnel (domain on Cloudflare)

`cloudflared` connects out to Cloudflare, so no inbound ports are needed. A
stable hostname needs a domain managed by Cloudflare (registration is not free).
Quick tunnels (`trycloudflare.com`) are free but get a random URL per restart and
are not meant for production.

Do not put the dashboard on the open internet without one of these. If you only
need API access, keep the dashboard on loopback and expose nothing.

## 6. Health, restarts, logs

- Health endpoint: `GET /api/ping` (unauthenticated, returns 200 when the server
  is up). Compose and the image both use it.
- Restart policy: `unless-stopped`, already set in `docker-compose.yml`.
- Check state:

```bash
docker compose ps
curl -fsS http://127.0.0.1:3001/api/ping && echo ok
docker inspect --format '{{.State.Health.Status}}' $(docker compose ps -q freellmapi)
```

- Logs:

```bash
docker compose logs -f --tail=200 freellmapi
```

The `docker-compose.caddy.yml` override rotates container logs (10 MB × 3). If
you run only the base file and want rotation, add the same `logging:` block to
the `freellmapi` service. Provider keys and the unified key are not logged.

## 7. Backup and restore

Three layers, use at least the first two.

**In-app backups.** The dashboard has a **Backups** page with on-demand dumps, a
schedule, and restore. Dumps use SQLite's backup API, so they are consistent
while the server runs.

**Encrypted automatic backup.** Set one target in `.env` and the server restores
from it on boot if the database is missing, and uploads fresh copies on an
interval:

```bash
FREEAPI_DB_BACKUP_PATH=/app/server/data/freellmapi.db.backup
# or FREEAPI_DB_BACKUP_URL=https://... with FREEAPI_DB_BACKUP_TOKEN
FREEAPI_DB_BACKUP_KEY=<separate 64-hex key, or omit to use ENCRYPTION_KEY>
FREEAPI_DB_BACKUP_INTERVAL_MS=300000
```

If the target is a path inside the volume, copy it off the host regularly; a
backup on the same disk is not a backup.

**Cold copy of the volume** (also captures anything else in `data/`):

```bash
docker compose stop freellmapi
docker run --rm \
  -v freellmapi_freellmapi-data:/data:ro \
  -v "$PWD/backups":/backup \
  alpine tar czf /backup/freellmapi-$(date +%F-%H%M).tar.gz -C /data .
docker compose start freellmapi
cp .env "backups/env-$(date +%F-%H%M).bak"
```

Check the volume name with `docker volume ls`; it is `<project>_freellmapi-data`
and the project name defaults to the directory name.

**Restore** (server stopped, same volume name):

```bash
docker compose stop freellmapi
docker run --rm \
  -v freellmapi_freellmapi-data:/data \
  -v "$PWD/backups":/backup \
  alpine sh -c 'rm -rf /data/* && tar xzf /backup/freellmapi-YYYY-MM-DD-HHMM.tar.gz -C /data'
docker compose start freellmapi
```

Restore the matching `.env` too. A database restored without its original
`ENCRYPTION_KEY` starts, but every stored provider key fails to decrypt and must
be re-entered.

**Rotating the encryption key** (only if it leaked): follow
[docs/en/install/01-install.md](docs/en/install/01-install.md#rotating-the-encryption-key).
Do not simply replace the key; the data must be re-encrypted.

## 8. From an iPhone, step by step

1. Run the server on an always-on machine at home (Raspberry Pi, mini PC, NAS).
2. Install Tailscale on that machine and on the iPhone, sign both into the same
   free personal tailnet.
3. Set `HOST_BIND` to the host's Tailscale IP (`100.x.y.z`) in `.env`, then
   `docker compose up -d`.
4. In Safari open `http://100.x.y.z:3001`. The first sign-up asks for the setup
   code from `docker compose logs freellmapi | grep "First-run setup code"`.
5. Create the account, then **Share → Add to Home Screen** for an app-like icon.
6. On **Keys**, add provider keys, or use the keyless providers as-is.
7. On **Keys → Unified API key**, tap **Copy**.
8. Paste that key and the base URL (`http://100.x.y.z:3001/v1`) into any iOS app
   that accepts a custom OpenAI-compatible endpoint, or test in the built-in
   **Playground** first.

For HTTPS on the phone without a domain, enable HTTPS certificates for the
tailnet and use `tailscale serve` in front of the app. If you prefer a public
URL, use the Caddy or Cloudflare option instead and keep the setup-code gate on.

## 9. Free hosting: what actually works

Checked December 2026. Limits change; verify before committing.

| Service | Long-running container | Persistent disk | Free? | Verdict |
|---|---|---|---|---|
| Your own hardware | yes | yes | yes | **Recommended.** No card, no limits, full control |
| Oracle Cloud Always Free | yes | 200 GB block volume | yes within limits | **Viable.** ARM A1 allowance is 1,500 OCPU-hours + 9,000 GB-hours per month (2 OCPU + 12 GB running continuously). Card required for identity verification; Always Free resources are not charged. Idle instances (under 20% CPU, network, and memory over 7 days) may be reclaimed, so a quiet router can be stopped |
| Google Cloud free tier | yes | 30 GB disk | yes within limits, **billing account required** | Possible, but 1 GB/month egress and a card on file make it a poor fit for streaming LLM traffic |
| Fly.io Free plan | yes | yes (volumes) | $1 credit, then $5/month allowance **after adding a card** | Works technically; usage beyond $5 bills. Not risk-free |
| Render free web service | sleeps after inactivity | **no persistent disk** | yes | Not suitable: SQLite is wiped on redeploy |
| Koyeb free instance | 0.25 vCPU / 1 GB | **volumes disabled on free** | yes | Not suitable: no persistent storage |
| Railway | yes | yes | trial credit, then paid | Not free |
| Hugging Face Spaces | yes (Docker) | ephemeral; persistent storage is paid | partially | Not suitable |
| Cloudflare Containers | yes | yes | paid | Not free |
| GitHub Codespaces | dev only | ephemeral | free minutes | Not a server |

No option here is both permanently free and risk-free without a card except
hardware you already own. Nothing was deployed, purchased, or billed as part of
this work.

## 10. Security checklist

- [ ] `.env` is `chmod 600`, not committed, and backed up separately from the DB.
- [ ] `ENCRYPTION_KEY` is 64 hex characters and stored in a password manager.
- [ ] The dashboard is reachable only over loopback, a tailnet, or HTTPS.
- [ ] The first account exists, so the setup-code window is closed.
- [ ] `ALLOWED_HOSTS` is set if the app is reachable by a public hostname
      (blocks DNS-rebinding requests with foreign Host headers).
- [ ] `TRUST_PROXY=1` only when a proxy is actually in front.
- [ ] `FREEAPI_BLOCK_PRIVATE_PROVIDER_URLS=true` on a VPS or anywhere the
      dashboard is shared: custom provider, proxy, and Fetch Relay URLs then
      cannot reach loopback, RFC1918, or cloud metadata addresses.
- [ ] Backups are copied off the host and a restore has been rehearsed once.
- [ ] `docker compose down -v` is never used on this stack.

## 11. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Page hangs from another device | Port published on loopback | `HOST_BIND=0.0.0.0` or bind the Tailscale IP |
| Sign-up asks for a code | Request is not loopback | Read the code from the log; it disappears after the first account |
| `ENCRYPTION_KEY` error on start | Missing or not 64 hex chars | Regenerate into `.env` (a new key cannot read old provider keys) |
| Provider keys show as undecryptable | Key changed or DB restored without its key | Restore the original key, or re-enter the provider keys |
| Container healthy but API 401 | Wrong unified key | Copy it again from **Keys → Unified API key** |
| `docker compose down -v` was run | Volumes deleted | Restore the last cold backup and `.env` |
| Certificate not issued | DNS or ports 80/443 | Point DNS at the host, open the ports, check `docker compose logs caddy` |
