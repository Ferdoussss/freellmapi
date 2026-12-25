# Final status

Date: 2026-12-25
Repository: <https://github.com/Ferdoussss/freellmapi>
Verified image: `ghcr.io/ferdoussss/freellmapi:main`
(OCI index `sha256:90fc3a49430f9db22f10c4f00ca4a7eb6fae0143b36bbd5c9159c8c7760c0d74`)

## The honest summary

| Question | Answer |
|---|---|
| Is the repository complete and verified? | **Yes.** Build, tests, image, persistence, encryption, backup and restore were exercised on this image, not just "written". |
| Is the Docker image published and pullable? | **Yes**, multi-arch, from GHCR, no login required. |
| Is FreeLLMAPI running on a public HTTPS URL right now? | **No.** There is no free host that gives persistent Docker + persistent SQLite + HTTPS with no card, so nothing was deployed or billed. |
| Can you be online without paying and without Codespaces? | **Yes** — on a computer you own, with a free Tailscale HTTPS URL. About 15 minutes, see [How to be online](#how-to-be-online). |
| Was any card, trial, or subscription used? | **No.** |

Nothing below is a claim about a deployment that does not exist. Where something
needs your hardware or your credentials, it says so.

## What was done in this pass

| Area | Change | Why |
|---|---|---|
| Published image | New `smoke` job in `.github/workflows/docker.yml` | A green build only proves the layers were produced. The job now pulls the `sha-<commit>` tag, asserts the manifest really carries `linux/amd64` + `linux/arm64`, boots the image, and requires `/api/ping` = 200, unauthenticated `/v1/models` = 401, and `FREELLMAPI_COMMIT_SHA` baked in — so "published" means "pullable and runnable" |
| Deployment contract | `scripts/deployment-config.test.mjs` + `npm run test:deploy` | 12 assertions pin the fork image name, the named volume, the loopback bind, `no-new-privileges`, the Caddy SSE passthrough (`flush_interval -1`), HSTS, `TRUST_PROXY=1`, the `FREELLMAPI_COMMIT_SHA` build arg, the lowercased GHCR name, the non-PR publishing gate, the smoke job, and `GITHUB_TOKEN`-only secret usage. Upstream rewrites these files; a silent regression here ships a stack that boots but loses its database |
| Restore script | `scripts/freeapi-restore.sh` probes the port compose actually published, and accepts a `healthy` container as success | It used `$PORT` from *this shell*, not the project `.env`. A stack publishing 3102 was restored correctly and then reported "app did not become healthy", which pushes people into an unnecessary rollback. Reproduced, fixed, re-run: `restore complete; /api/ping answers on port 3102` in 3 s |
| Backup script | Local archives and `.sha256` sidecars are `chmod 600` | The archive contains `config/.env`, i.e. `ENCRYPTION_KEY`. The directory was already 700; the files were 644 |
| Compose | `security_opt: no-new-privileges:true` | The entrypoint needs root only to repair volume ownership, then drops to uid 1000 with `setpriv`. Verified: server process is `uid=1000`, container healthy, `/api/ping` 200 |
| Docs | Rewrote [FREE_DEPLOYMENT.md](FREE_DEPLOYMENT.md); new [IPHONE_SETUP.md](IPHONE_SETUP.md), [API_INTEGRATION.md](API_INTEGRATION.md), this file; rewrote [SECURITY_CHECKLIST.md](SECURITY_CHECKLIST.md); updated [DEPLOYMENT.md](DEPLOYMENT.md), [FORK.md](FORK.md), [docker/README.md](docker/README.md), `README.md` banner | Codespaces is removed from every path. The old `FORK.md` said the compose default was upstream `:latest` while the file said `ghcr.io/ferdoussss/freellmapi:main`; the free-host table claimed Oracle was viable despite requiring a card |
| Backup/restore docs | `DROPBOX_BACKUP_GUIDE.md`, `RESTORE_GUIDE.md` | Codespaces-only instructions replaced with host instructions |

## Evidence: repository checks

| Check | Command | Result |
|---|---|---|
| Full test suite | `npm test` | **exit 0** — bootstrap 5, hooks 9, deploy 12, docker-entrypoint 3, backup 6, server 92 files / 6981 passed + 6 skipped, cli 8 files / 224 passed + 1 skipped, client 92 files / 649 passed |
| Lint | `npm run lint` | exit 0 (server + cli, no warnings) |
| Production build | `npm run build` | exit 0 (server dist + client bundle) |
| Image build from source | `docker build --build-arg FREELLMAPI_COMMIT_SHA=$(git rev-parse HEAD)` | exit 0 |
| Compose overlay | `docker compose -f docker-compose.yml -f docker-compose.caddy.yml config` | valid; `TRUST_PROXY="1"`, 80/443 published, app on loopback |
| Caddyfile | `caddy validate --adapter caddyfile` | `Valid configuration` |
| Secret scan | `git grep` for `gsk_`, `sk-`, `ghp_`, `AKIA`, private keys, `ENCRYPTION_KEY=` | no matches, including history |
| Tracked secrets | `git ls-files \| grep -E '\.env$\|\.db$\|encryption-key'` | none |

## Evidence: published image

```
ghcr.io/ferdoussss/freellmapi:main        OCI image index
  sha256:90fc3a49…0d74                    (index)
  ├─ linux/amd64  sha256:2887dff2…6710
  ├─ linux/arm64  sha256:e328a4be…263e
  └─ attestation  sha256:4149b691…8c30
```

Tags published: `main`, `sha-cfe37de`, `sha-89a23e9`, `sha-49bea4e`, `sha-7f38f92`,
`sha-1133270`, `sha-beac20a`. No `latest` tag anywhere — every published tag names
a commit.

Provenance: `docker image inspect` reports
`FREELLMAPI_COMMIT_SHA=cfe37dec099828b1fe691e7bb01922e49626a7a3` for the
`:main` image, so the running code can be traced to a commit.

## Evidence: live API matrix

A fresh deployment of the published image (new volume, new `ENCRYPTION_KEY`,
`--security-opt no-new-privileges`, loopback publish) on 2026-12-25:

| Test | Result |
|---|---|
| `GET /api/ping` (no auth) | **200** `{"status":"ok",…}` |
| `POST /api/auth/setup` with the logged one-time code | **201** + session token |
| Same setup replayed with the same code | **409** (single-use) |
| `GET /api/settings/api-key` (session) | **200**, unified key 59 chars, never logged |
| `GET /v1/models` without a key | **401** |
| `GET /v1/models` with a wrong key | **401** |
| `GET /v1/models` with the unified key | **200**, 368 models |
| `POST /v1/chat/completions` `model="auto"` | **200** in 2.55 s, served by Nvidia (`nvidia/nemotron-3.5-lightning:free`) with no provider key configured |
| `POST /v1/chat/completions` `stream=true` | **200**, 25 SSE events, `data: [DONE]` terminator |
| `POST /v1/chat/completions` pinned model (manual selection) | **200** in 5.36 s, `model` echoes the requested id |
| `POST /v1/chat/completions` unknown model | **404** `model_not_found` |
| `GET /v1/models/{id}` for a listed id (`auto`, `fusion`, `claude-opus-4-5`) | **200** |
| `GET /v1/docs`, `GET /v1/openapi.json` | **200** |
| `GET /v1/providers` | **200** |
| `POST /api/keys` with a clearly-labelled fake test key | **201**, then **deleted** |
| Key material at rest (`encrypted_key` column) | ciphertext only, 108 chars; `select count(*) … like '%TESTONLY%'` = **0** |
| Container restart, same unified key | **200**, 368 → 368 models; admin session still valid; unified key unchanged |
| Own rate limiter (`PROXY_RATE_LIMIT_RPM=5`) | requests 1–5 answered, 6–9 → **429** `Rate limit exceeded: more than 5 requests per minute. Retry in 60s.` |
| Provider fallback | the router walks candidate keys and aggregates failures; observed in a restore drill where all candidate provider keys were invalid and the response was **502** naming failed authentication rather than a silent 200. Per-provider 429 handling is upstream logic, unchanged by this fork |

Model counts change with the catalog feed; 368 was the value on this image.

## Evidence: backup and restore

| Step | Result |
|---|---|
| `./scripts/freeapi-backup.sh --local-only` | archive built, decrypt-verified before it is kept, `local copy: …tar.gz.enc`, mode `600` |
| `./scripts/freeapi-restore.sh --verify <archive>` | `checksum ok`, `verified: … decrypts and unpacks` |
| Mutate after the backup (added a key labelled `post-backup-marker`) | 10 → 11 keys |
| `./scripts/freeapi-restore.sh --promote <archive> --yes` | safety snapshot taken, app stopped, volume swapped, app started, `restore complete; /api/ping answers on port 3102` |
| State after restore | 11 → 10 keys, `post-backup-marker` gone, pre-existing `backup-marker` back, admin session still valid, `/api/ping` 200 |
| Dropbox upload | not exercised: no Dropbox credentials were configured. Local mode and the Dropbox API contract are covered by `scripts/freeapi-backup.test.mjs` (6 tests, passing) |

## CI is blocked by GitHub, not by this branch

GitHub reports `Actions has been disabled for this repository`, so no workflow run
was created for the branch or for the pull request:

```
$ gh workflow run ci.yml --ref chore/final-completion
could not create workflow dispatch event: HTTP 422:
Actions has been disabled for this repository.
```

The newest workflow runs on `main` are from 2026-12-19. Re-enabling Actions is a
repository setting (Settings → Actions → General → Allow all actions and reusable
workflows). The GitHub App used for this work has no admin rights on the repository,
so the switch could not be flipped from here. It is not a billing change: Actions
minutes are free for public repositories and this repository is public.

Everything CI would have run was executed locally on Node 24 instead:

| CI job | Local equivalent | Result |
|---|---|---|
| Test & build (Node 20/22/24) | `npm test`, `npm run lint`, `npm run build` | exit 0 |
| Docker build | `docker build` from this branch | exit 0 |
| Manifest check | `docker buildx imagetools inspect` | amd64 + arm64 present |
| Workflow syntax | `actionlint .github/workflows/ci.yml .github/workflows/docker.yml` | exit 0 |

The published `:main` image is built from `cfe37dec`. This branch changes docs,
tests, compose and the backup/restore scripts, no server or client source, so the
image and the branch ship the same product. Once Actions is re-enabled the new
`smoke` job re-verifies the image on the merge commit.

## What is not done, and why

1. **No public deployment.** No free host satisfies persistent Docker + persistent
   SQLite + HTTPS + no card. Every candidate and the exact documented reason is in
   [FREE_DEPLOYMENT.md](FREE_DEPLOYMENT.md#8-why-not-a-free-cloud-host) and
   [DEPLOYMENT.md](DEPLOYMENT.md#9-free-hosting-what-actually-works). Oracle Cloud
   Always Free would fit technically but requires a credit or debit card for
   identity verification, which the brief forbids. No account, card, or billing was
   created.
2. **No permanent URL exists yet.** Inventing one would be false. The moment you
   run two commands on a machine you own, `https://<host>.<tailnet>.ts.net`
   becomes that URL — see below.
3. **No real provider credentials were configured.** The brief forbids asking for
   keys in issues, files, or logs, so provider-specific tests use the keyless
   providers that ship with the app. Adding your own keys in the dashboard is
   enough; nothing else changes.
4. **OpenHands Cloud (`app.all-hands.dev`) cannot be pointed at a custom base URL
   from this repository.** If your account exposes a self-hosted/custom model
   field, use the three values from [API_INTEGRATION.md](API_INTEGRATION.md); the
   OpenHands CLI/SDK path (`LLM_BASE_URL`) always works.
5. **Raspberry Pi / always-on hardware is required** for a permanent endpoint. If
   you have none, the storage-independent fallback is: run it wherever you can
   temporarily, keep the encrypted Dropbox backups, and restore later — the
   database will not survive an ephemeral host.

## How to be online

On the machine that will run it (must stay on):

```bash
git clone https://github.com/Ferdoussss/freellmapi.git && cd freellmapi
printf 'ENCRYPTION_KEY=%s\nHOST_BIND=127.0.0.1\nPORT=3001\n' "$(openssl rand -hex 32)" > .env
chmod 600 .env                      # save ENCRYPTION_KEY in a password manager
docker compose up -d                # published image, multi-arch
curl -fsS http://127.0.0.1:3001/api/ping

curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up                   # enable HTTPS certs in the admin console (DNS)
tailscale status --json | grep DNSName
sudo tailscale serve --bg 3001      # https://<host>.<tailnet>.ts.net
```

Then follow [IPHONE_SETUP.md](IPHONE_SETUP.md) for the phone and
[API_INTEGRATION.md](API_INTEGRATION.md) for the client apps. Full walkthrough:
[FREE_DEPLOYMENT.md](FREE_DEPLOYMENT.md).

## Integration values (fill in after deployment)

| Setting | Value |
|---|---|
| Base URL | `https://YOUR-HOST.YOUR-TAILNET.ts.net/v1` |
| API key | your `freellmapi-…` unified key, from **Keys → Unified API key** |
| Default model | `auto` |
| Health check (no auth) | `https://YOUR-HOST.YOUR-TAILNET.ts.net/api/ping` |

There is no shared or default key in this repository, and none can be: the
unified key is generated per install and stored encrypted in your database.

## Limitations worth knowing

- The dashboard password is the only app-level factor; with Tailscale the tailnet
  identity is the second one.
- A public Funnel URL exposes the login page to the internet. Prefer the private
  `tailscale serve` URL.
- Free providers rate-limit and sometimes reject keys; `auto` turns that into a
  retry, not an outage, but a `429`/`502` can still reach you when every candidate
  is exhausted or invalid.
- Chat responses report the upstream model id, which is not always a retrievable
  `/v1/models/{id}` entry (upstream behaviour, unchanged here).
- Backups only run while the host is on, and losing both the disk and the
  off-host archives means the data is gone.
- Losing `ENCRYPTION_KEY` makes the stored provider keys unreadable. Back it up
  separately from the database.

## Reproduce this verification

```bash
npm ci && npm test && npm run lint && npm run build

docker pull ghcr.io/ferdoussss/freellmapi:main
docker buildx imagetools inspect ghcr.io/ferdoussss/freellmapi:main   # both platforms
docker run -d --name flm -p 127.0.0.1:3001:3001 \
  --security-opt no-new-privileges:true \
  -e ENCRYPTION_KEY="$(openssl rand -hex 32)" \
  -v flmdata:/app/server/data ghcr.io/ferdoussss/freellmapi:main
curl -fsS http://127.0.0.1:3001/api/ping
```

`npm run test:deploy` re-checks the deployment contract in about 0.1 s and is part
of `npm test`.
