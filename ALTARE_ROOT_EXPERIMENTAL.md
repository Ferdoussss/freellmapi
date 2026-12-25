# Altare: experimental root image

> **Status: experimental.** Prefer [`ALTARE_DEPLOYMENT.md`](ALTARE_DEPLOYMENT.md)
> (image `:altare`, uid 1000) whenever the platform can give the volume to
> uid 1000. This variant exists only for platforms that cannot set volume
> ownership, where `/data` arrives owned by root.

## Why it exists

The `:altare` image runs as uid 1000 and therefore needs `/data` to be owned by
uid 1000. Some platforms cannot change the ownership of a mounted volume, so
that image stops with:

```
altare-entrypoint: the data directory /data is not writable by uid=1000 gid=1000
(owner: 0:0 mode 755). ... This image never runs as root and never chowns a
mounted volume, so the platform has to provide a writable directory.
```

This variant removes that requirement by running the server as **uid 0** from the
first instruction. A root-owned `/data` is then writable with no ownership
configuration, no `chown`, and no capability request:

* no `setpriv`, `su`, `gosu`, `sudo` — the binaries are not in the image
* no `chown` at build or run time — the applet is not in the image either
* no user or group switching at any point; the process is root from PID 1
* SQLite (WAL), backups, restores and the encryption key stay in `/data`

## Image and settings

```
image: ghcr.io/ferdoussss/freellmapi:altare-root-experimental
port:  3001
data:  /data          (mount the Altare volume here; root-owned is fine)
env:
  PORT=3001
  HOST_BIND=0.0.0.0
  ENCRYPTION_KEY=<your existing 64-character hex key>
```

The image is public, so no registry credentials are needed.

Keep these **unchanged between restarts**:

| Setting | Why |
| --- | --- |
| `/data` volume | Holds `freeapi.db`, the WAL files, `backups/` and the local key file |
| `ENCRYPTION_KEY` | Encrypts stored provider keys; a new value makes them undecryptable |
| `FREEAPI_DB_PATH` | Defaults to `/data/freeapi.db`; must stay inside `/data` |
| `FREEAPI_DB_BACKUP_PATH` | If set, must be an absolute path inside `/data` |
| `PORT` / `HOST_BIND` | 3001 / 0.0.0.0 is the published contract |

`FREELLMAPI_HOST_BIND` defaults to `HOST_BIND`, which keeps the first-run
setup-code requirement intact. Authentication is unchanged: the dashboard
session, the unified proxy key and the `/v1/models` 401 are the same as in every
other variant.

## Security trade-offs of running as root

This is the important part. The image is a deliberate regression in
defence-in-depth:

1. **A compromised application is root inside the container.** Any RCE in the
   API, the dashboard or a dependency gets full read/write access to the whole
   container filesystem, not just `/data`. That includes the ability to modify
   the server's own code, which makes an intrusion persistent for the life of
   the container.
2. **The uid boundary is gone.** With the `:altare` image, a bug that lets an
   attacker write files cannot touch the application itself (root-owned) or the
   rest of the container. Here it can.
3. **Container escape is more valuable.** Escapes are runtime/kernel bugs; a
   root process inside the container usually needs fewer steps to turn one into
   host access than a uid 1000 process does.
4. **Files in `/data` become root-owned.** That includes `freeapi.db`,
   `backups/` and, in development mode, `.encryption-key`. Moving back to the
   non-root image later needs a one-time `chown` of the volume — the reverse of
   the problem this image solves.
5. **What does not change:** the process already holds the `ENCRYPTION_KEY` and
   every decrypted provider credential in memory, so an attacker with code
   execution could read them under either uid. The delta is container integrity,
   persistence and escape surface, not the secrecy of those secrets.

Mitigations that are built in, and that you should keep:

* no `setpriv`/`su`/`gosu`/`sudo`/`chown` binaries, and no package manager, so
  there is nothing to switch user with or to install tooling from
* `umask 077` in the entrypoint, so the database, WAL files and dumps are
  created `0600` instead of world-readable
* the entrypoint prints the effective capabilities (`CapEff`) and the `/data`
  owner on every start, and refuses to start when the data or backup directory is
  not writable — it never "repairs" ownership
* keep the platform's restricted capability set, no `--privileged`, and no host
  paths mounted other than the data volume
* treat this image as a temporary bridge, not the default

## Known limitation

Root without `CAP_DAC_OVERRIDE` can only write a directory it owns. If `/data`
belongs to another user — for example because the non-root `:altare` image ran
against it first and left uid 1000 files behind — startup fails with:

```
altare-root-entrypoint: the data directory /data is not writable by uid=0 gid=0
(owner: 1000:1000 mode 700, CapEff: 0=none). ... If the volume belongs to
another user ... the platform has to give it back to root, or use the non-root
:altare image with a volume owned by uid 1000. Do not delete the database to
work around this.
```

The startup log line reports the owner and the capability set, so the platform's
behaviour is visible without shell access:

```
altare-root-entrypoint: uid=0 gid=0 data=/data owner=0:0 mode 755 caps=...=none db=/data/freeapi.db host=0.0.0.0 port=3001
```

## Verifying a release

```bash
# manifest digest plus the per-platform digests behind it
docker buildx imagetools inspect ghcr.io/ferdoussss/freellmapi:altare-root-experimental

# the same checks the release ran: uid 0, root-owned volume, no chown,
# /api/ping, /v1/models auth, chat, streaming, backup, restore, restart
# persistence, capability-dropped startup, loud failure on a foreign volume
scripts/altare-root-docker-smoke.sh ghcr.io/ferdoussss/freellmapi:altare-root-experimental

# startup contract only
npm run test:altare-root
```

The image is published by `.github/workflows/docker-altare-root.yml`, which runs
the full test suite, lint and build first, publishes the single
`altare-root-experimental` tag for `linux/amd64` and `linux/arm64`, and then
smoke-tests what it published. It cannot write `:main`, `:altare`, `:latest` or
any immutable tag, and it never deletes an image.

## Rolling back

Switch the image back to `:altare` only after the volume is owned by uid 1000.
The database format is identical, so the data itself needs no migration:

```bash
# on a machine that can mount the volume
chown -R 1000:1000 /path/to/volume
```
