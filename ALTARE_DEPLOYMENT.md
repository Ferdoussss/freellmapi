# Deploying FreeLLMAPI on Altare (restricted Docker runtime)

This document covers the `altare` image variant only. It is built for platforms
that run containers with a restricted Linux capability set, such as Altare.
Everything the normal image does is preserved: API, dashboard, authentication,
provider routing, streaming, rate limiting, SQLite WAL, backups, restores and
encryption. What changes is how the container starts.

## Image

| | |
| --- | --- |
| Image | `ghcr.io/ferdoussss/freellmapi:altare` |
| Architectures | `linux/amd64`, `linux/arm64` |
| Port | `3001` |
| Persistent data path | `/data` |
| Runtime user | `node` (uid `1000`, gid `1000`) |
| Manifest digest | printed in the "Docker (Altare)" run summary; pin the deployment to it |

An immutable per-commit tag is published alongside it:
`ghcr.io/ferdoussss/freellmapi:altare-sha-<12-char-commit>`.

Pin either the `altare` tag or, for a fully reproducible deployment, the
manifest digest.

## Publishing the image

`.github/workflows/docker-altare.yml` builds this variant for `linux/amd64` and
`linux/arm64` on native GitHub runners, merges the two digests into one manifest
list, and then runs `scripts/altare-docker-smoke.sh` against the tag it just
published. It writes only `:altare` and `:altare-sha-<12-char-sha>`; it never
touches `:main`, `:latest`, `:sha-*` or a release tag, and it never deletes an
image.

It runs on pushes to `fix/altare-restricted-runtime`, on pull requests to `main`
(build only, no push), and manually once the file is on the default branch.

A push to `fix/altare-restricted-runtime` that touches one of the image inputs
triggers a release; once this file is on the default branch the workflow can
also be run manually. Every run prints the manifest digest in its job summary
and pins the build with an immutable `altare-sha-<12-char-sha>` tag, so pin a
deployment to that tag or digest rather than to the moving `:altare` tag.

The GHCR package is public, so the runtime pulls the image without registry
credentials:

```bash
docker pull ghcr.io/ferdoussss/freellmapi:altare
```

### Verifying a release

```bash
# manifest digest, plus the per-platform digests behind it
docker buildx imagetools inspect ghcr.io/ferdoussss/freellmapi:altare

# the same checks the release ran, against the published image
scripts/altare-docker-smoke.sh ghcr.io/ferdoussss/freellmapi:altare
```

`docker build -f Dockerfile.altare -t <tag> .` and
`scripts/altare-docker-smoke.sh <tag>` reproduce the same checks locally for
the host architecture.

## Required Altare settings

| Setting | Value |
| --- | --- |
| Region | Amsterdam, Netherlands (or any region) |
| Memory | 2 GiB |
| CPU | 100% |
| Disk | 10 GiB |
| Port | `3001` |
| Persistent volume mount path | `/data` |
| Volume owner | uid `1000`, gid `1000` (see [Volume ownership](#volume-ownership)) |

## Required environment variables

| Variable | Value | Why |
| --- | --- | --- |
| `PORT` | `3001` | HTTP port. Must match the exposed Altare port. |
| `HOST_BIND` | `0.0.0.0` | Interface the server binds. The entrypoint maps it to the server's `HOST` setting and to `FREELLMAPI_HOST_BIND` (which keeps the first-run setup code required for remote callers). `HOST=0.0.0.0` is accepted as the native spelling. |
| `ENCRYPTION_KEY` | a persistent 64-character hex secret | Encrypts the provider API keys stored in SQLite and fingerprints backups. Generate once with `node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"` (or `openssl rand -hex 32`) and keep it forever. |

The image already sets these defaults, so they do not need to be repeated:
`NODE_ENV=production`, `PORT=3001`, `HOST=0.0.0.0`,
`FREEAPI_DB_PATH=/data/freeapi.db`, `FREELLMAPI_INSTALL_METHOD=docker`,
`FREELLMAPI_HOST_BIND=0.0.0.0`.

Optional variables behave exactly as in the standard image:

| Variable | Default | Purpose |
| --- | --- | --- |
| `FREEAPI_DB_PATH` | `/data/freeapi.db` | SQLite file. Any path inside `/data`. Do not move it outside the volume. |
| `FREEAPI_DB_BACKUP_PATH` | unset | A file the backup pump writes on an interval. Use an absolute path under `/data`, for example `/data/backups/freeapi.db`; a relative path resolves against the working directory (`/app`) and would be lost on restart. |
| `FREEAPI_DB_BACKUP_TARGET` / `FREEAPI_DB_BACKUP_URL` | unset | Off-site destination (HTTP PUT) for the encrypted backup pump. |
| `FREEAPI_DB_BACKUP_KEY` | `ENCRYPTION_KEY` | Key for the backup pump payloads. |
| `FREEAPI_DB_BACKUP_INTERVAL_MS` | `300000` | Backup pump interval. |
| `FREEAPI_CONFIG_JSON` / `FREEAPI_CONFIG_PATH` | unset | Declarative provider/model/admin bootstrap, applied on every boot. |
| `TRUST_PROXY` | `false` | Set to `1` when Altare's proxy sits in front and you need the real client IP. |
| `ALLOWED_HOSTS` | unset | Comma-separated hostnames when you use a custom domain (DNS-rebinding guard). |
| `PROXY_RATE_LIMIT_RPM` | `120` | Inbound rate limit for `/v1`. |

There is no `DISCORD_*`, Tailscale or Docker Compose requirement. Nothing has to
run inside the container except the Node.js server that the image's `CMD`
starts. The container does not need a shell at runtime and does not need to be
exec'd into for normal operation.

## Volume ownership

The image runs as uid `1000` / gid `1000` and deliberately contains no
`setpriv`, `su`, `gosu` or `sudo`. It never chowns a mounted volume and never
falls back to root. `/data` is therefore writable only if Altare mounts it with
ownership that uid `1000` can write.

- In a fresh `docker volume`, Docker copies `/data`'s ownership from the image,
  so it is already `1000:1000` and works with no extra configuration.
- On Altare, set the volume's owner (or the platform's "run as user" / volume
  permissions option) to **uid 1000, gid 1000**. If the platform instead always
  mounts volumes as `root:root` with mode `0755`, the container cannot write
  and refuses to start.

The entrypoint makes this explicit rather than silent. When `/data` is not
writable it exits with, for example:

```
altare-entrypoint: the data directory /data is not writable by uid=1000 gid=1000
(owner: 0:0 mode 755). Set the Altare volume's ownership to uid 1000 / gid 1000
(or use the platform's volume-owner setting for user 1000). This image never runs
as root and never chowns a mounted volume, so the platform has to provide a
writable directory.
```

Do not work around that message by running the container as root, by deleting
the database, or by disabling the entrypoint. Running as root is refused
outright (`refusing to start as root (uid 0)`), and the image is not tested in
that configuration.

To check a volume before changing the deployment, run a throwaway container:

```bash
docker run --rm -v <volume>:/data ghcr.io/ferdoussss/freellmapi:altare \
  sh -c 'id -u; stat -c "%u:%g %a" /data'
# expected: 1000, then 1000:1000 770
```

## What must stay identical between restarts

Change any of these and the running installation stops behaving as the same
installation:

| Setting | Must stay | Consequence if changed |
| --- | --- | --- |
| `ENCRYPTION_KEY` | identical, forever | Provider keys in SQLite become undecryptable, and backups from before the change are rejected on restore (key fingerprint mismatch). The image never generates a replacement. |
| `/data` volume | the same volume, mounted at `/data` | A new volume is a new, empty installation: no accounts, no provider keys, no history. |
| `FREEAPI_DB_PATH` | `/data/freeapi.db` (default) | Pointing it outside `/data` puts the database on ephemeral container storage. |
| `FREEAPI_DB_BACKUP_*` | same values | A different backup key makes existing off-site backups unreadable. |
| `PORT` | `3001` | The Altare port mapping and the image healthcheck both target it. |
| Image digest or tag | pin one | A moving tag may pick up a different release, which can require migrations. Migrations are forward-only. |

The volume holds everything stateful: `freeapi.db` plus its `-wal`/`-shm`
sidecars, the `backups/` directory, scheduled dump files, and — only in
non-production runs without `ENCRYPTION_KEY` — the `.encryption-key` file. Do not
delete or rename those files while the container is running.

## First dashboard account

Because the image is reachable from the platform's proxy, the server treats
sign-up as remote and requires the one-time setup code printed in the container
log:

```
First-run setup code: XXXXXXXX
```

Create the first account with that code, or bootstrap a password account
declaratively so no setup code is needed:

```json
{
  "admin": { "email": "you@example.com", "password": "a-long-password" }
}
```

Set it as `FREEAPI_CONFIG_JSON`. It is applied only while no account exists, so
it cannot take over an installation later.

## Backups and restores

Both paths are unchanged, and both stay on the persistent volume:

- **Dashboard backups** (`/api/backups`) write dumps into `/data/backups` and
  restore from there. Restoring is bound to the same `ENCRYPTION_KEY` and the
  same schema version.
- **Backup pump** (`FREEAPI_DB_BACKUP_*`) writes to `FREEAPI_DB_BACKUP_PATH`
  inside `/data`, or uploads encrypted payloads to an HTTP or Hugging Face
  target. On boot, an empty database is restored from that target.

`FREEAPI_DB_BACKUP_PATH` is used as given and relative paths resolve against
the container working directory (`/app`), so set it to an absolute path under
`/data`, for example `/data/backups/freeapi.db`.

SQLite runs in WAL mode with `synchronous=NORMAL`, a 5-second busy timeout, and
foreign keys on. The sidecars live next to the database inside `/data`, so a
container restart never loses committed data.

## Altare checklist

1. Create a 10 GiB persistent volume mounted at `/data`, owned by uid 1000 / gid 1000.
2. Set the image to `ghcr.io/ferdoussss/freellmapi:altare`.
3. Expose container port `3001`.
4. Set `PORT=3001`, `HOST_BIND=0.0.0.0`, and a persistent
   `ENCRYPTION_KEY` (64 hex characters).
5. Deploy, then confirm the log contains
   `altare-entrypoint: uid=1000 gid=1000 ...` and
   `Server running on http://0.0.0.0:3001`.
6. Confirm `GET /api/ping` returns HTTP 200 through the public URL.
7. Create the first account with the setup code from the log (or the declarative
   `admin` entry), then remove `FREEAPI_CONFIG_JSON` if you only used it for
   bootstrap.
8. Verify the deployment restarts cleanly: restart the container and confirm the
   account, provider keys and history are still there, and the unified API key
   is unchanged.

## Platform limitations to be aware of

- **Volume ownership is the one hard requirement.** If Altare cannot mount the
  volume writable by uid 1000, this image cannot run there without compromising
  the security model. Running as root is refused.
- **Single instance.** SQLite is a single-writer database on a single volume.
  Do not scale this deployment to more than one replica against the same volume.
- **No Docker Compose.** None of the compose-only behaviour (port publishing to
  loopback, `host.docker.internal`) is needed. If you reach a proxy on the host,
  configure `PROXY_URL` explicitly.
- **No shell access needed.** Troubleshooting happens through the container log
  and `/api/ping`. The entrypoint's permission and key errors are written to
  stderr before the server starts.
- **Forward-only migrations.** Rolling the image back to an older release after
  a migration is not supported; restore a backup instead.
