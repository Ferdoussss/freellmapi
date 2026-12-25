# Fork notes

This repository is a fork of [tashfeenahmed/freellmapi](https://github.com/tashfeenahmed/freellmapi).
Upstream owns the product and its documentation; this file only covers what is different here and
how to keep the fork healthy.

## What is different

- **GHCR image name is lowercased.** GHCR rejects uppercase repository paths and this fork's owner
  is `Ferdoussss`, so `.github/workflows/docker.yml` computes
  `ghcr.io/${GITHUB_REPOSITORY_OWNER,,}/freellmapi` instead of using `github.repository_owner`
  directly.
- **CI can be started manually.** `.github/workflows/ci.yml` keeps `workflow_dispatch`.
- **The compose image defaults to the fork.** `docker-compose.yml` reads
  `${FREELMAPI_IMAGE:-ghcr.io/ferdoussss/freellmapi:main}`, so `docker compose up -d` uses this
  fork's published image (`:main` plus an immutable `:sha-<commit>` — never `:latest`).
- **The published manifest is smoke-tested.** After the multi-arch merge job,
  `.github/workflows/docker.yml` pulls the `sha-<commit>` tag, asserts the manifest really carries
  `linux/amd64` and `linux/arm64`, boots the image, and requires `/api/ping` = 200, an
  unauthenticated `/v1/models` = 401, and `FREELLMAPI_COMMIT_SHA` baked into the image.
- **Deployment config is regression-tested.** `scripts/deployment-config.test.mjs`
  (`npm run test:deploy`) pins the compose image, the named volume, the loopback bind, the Caddy SSE
  passthrough, the `FREELLMAPI_COMMIT_SHA` build arg, the lowercased GHCR name, and the
  `GITHUB_TOKEN`-only secret usage.
- **HTTPS front door and production guide.** `docker-compose.caddy.yml`, `docker/Caddyfile`,
  [DEPLOYMENT.md](DEPLOYMENT.md), and the free no-card path in
  [FREE_DEPLOYMENT.md](FREE_DEPLOYMENT.md) with [IPHONE_SETUP.md](IPHONE_SETUP.md),
  [API_INTEGRATION.md](API_INTEGRATION.md), [SECURITY_CHECKLIST.md](SECURITY_CHECKLIST.md) and
  [FINAL_STATUS.md](FINAL_STATUS.md).

Everything else tracks upstream `main`.

## Staying current

```bash
git remote add upstream https://github.com/tashfeenahmed/freellmapi.git   # once
git fetch upstream
git checkout -b chore/sync-upstream-$(date +%Y-%m)
git merge upstream/main
```

Expect the only recurring conflict to be `.github/workflows/docker.yml`. Resolve it by keeping the
lowercase `steps.image.outputs.image` references, dropping upstream's `env.IMAGE`, and keeping the
`smoke` job. `npm run test:deploy` fails loudly if any of that contract regresses.

## Local verification

```bash
npm ci
npm test                    # all suites, including test:deploy, docker-entrypoint, backups
npm run lint
npm run build
```

Runtime smoke test against the published image:

```bash
docker run -d --name flm -p 127.0.0.1:3001:3001 \
  -e ENCRYPTION_KEY="$(openssl rand -hex 32)" \
  -v flmdata:/app/server/data ghcr.io/ferdoussss/freellmapi:main
curl -fsS http://127.0.0.1:3001/api/ping
```

The first-run setup code is printed in the server log. The unified API key is never logged; open
**Keys → Unified API key** to reveal it. [FINAL_STATUS.md](FINAL_STATUS.md) lists the exact
endpoints and results of the last verification run.

## Secrets

`.env`, `data/`, and `.encryption-key` are ignored by git. Never commit real provider keys,
`ENCRYPTION_KEY`, or a database file. Use `.env.example` as the template.
