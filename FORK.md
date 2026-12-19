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
- **The compose image is selectable.** `docker-compose.yml` reads
  `${FREELMAPI_IMAGE:-ghcr.io/tashfeenahmed/freellmapi:latest}`, so the fork image
  (`ghcr.io/ferdoussss/freellmapi:main`) can be used without editing the file.
- **HTTPS front door and production guide.** `docker-compose.caddy.yml`,
  `docker/Caddyfile`, and [DEPLOYMENT.md](DEPLOYMENT.md).

Everything else tracks upstream `main`.

## Staying current

```bash
git remote add upstream https://github.com/tashfeenahmed/freellmapi.git   # once
git fetch upstream
git checkout -b chore/sync-upstream-$(date +%Y-%m)
git merge upstream/main
```

Expect the only recurring conflict to be `.github/workflows/docker.yml`. Resolve it by keeping the
lowercase `steps.image.outputs.image` references and dropping upstream's `env.IMAGE`.

## Local verification

```bash
npm ci
npm run test -w server      # ~7 min, ~7k tests
npm run test -w cli
npm run test -w client --if-present
npm run lint
npm run build
```

Runtime smoke test:

```bash
FREEAPI_DB_PATH=/tmp/freellmapi-demo/freeapi.db PORT=3001 npm run dev -w server
```

The first-run setup code is printed in the server log. The unified API key is never logged; open
**Keys → Unified API key** to reveal it.

## Secrets

`.env`, `data/`, and `.encryption-key` are ignored by git. Never commit real provider keys,
`ENCRYPTION_KEY`, or a database file. Use `.env.example` as the template.
