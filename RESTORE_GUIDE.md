# Restore guide

Recovery is deliberately two-step: extract into a staging folder first, then
promote into the running install only when you have looked at what you are
restoring. The production volume is never touched until `--promote --yes`.

## Before you start

- The **backup passphrase** (from your password manager).
- Dropbox credentials, if the backup is only in Dropbox:
  `~/.config/freellmapi/backup.env`, or re-run `./scripts/dropbox-authorize.sh`.
- The **`ENCRYPTION_KEY`** that belongs to the restored database. It is inside
  the backup at `config/.env`. A database restored with a different key starts
  but cannot decrypt the stored provider keys.

## 1. See what is available

```bash
cd /workspaces/freellmapi
./scripts/freeapi-restore.sh --list
```

Prints `daily` and `weekly` entries with sizes, or the local files when Dropbox
is not configured.

## 2. Check the archive

```bash
./scripts/freeapi-restore.sh --verify freellmapi-YYYYMMDD-HHMMSS.tar.gz.enc
```

Downloads if needed, checks the `.sha256` sidecar, decrypts, unpacks the listing.
A wrong passphrase or a corrupt file fails here, before anything else happens.

## 3. Extract to a staging folder

```bash
./scripts/freeapi-restore.sh --extract freellmapi-YYYYMMDD-HHMMSS.tar.gz.enc \
  --target ~/freellmapi-restore/check
ls -l ~/freellmapi-restore/check
cat ~/freellmapi-restore/check/MANIFEST.txt
```

You now have `data/freeapi.db` and `config/.env` in a throwaway directory. The
live install is untouched.

Optional: open the restored database to sanity-check it:

```bash
docker run --rm -v ~/freellmapi-restore/check:/r alpine \
  sh -c 'apk add --no-cache sqlite >/dev/null 2>&1; sqlite3 /r/data/freeapi.db "PRAGMA integrity_check; select count(*) from api_keys;"'
```

## 4. Promote into the running install

```bash
./scripts/freeapi-restore.sh --promote freellmapi-YYYYMMDD-HHMMSS.tar.gz.enc --yes
```

What it does, in order:

1. Refuses to run without `--yes`.
2. Snapshots the current volume to
   `~/freellmapi-backups/pre-restore-<stamp>.tar.gz.enc` — your rollback point.
3. Stops the app.
4. Removes `-wal`/`-shm` sidecars and copies the restored database into the
   `freellmapi-data` volume.
5. Starts the app and waits for `/api/ping`.
6. Tells you to compare `config/.env` with the current `.env` before copying it.

If the app does not become healthy, the command fails and prints the rollback
command.

## 5. Verify

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3001/api/ping   # 200
```

Then open the dashboard, sign in, and confirm your providers, keys and history
are back. If provider keys show as undecryptable, the `ENCRYPTION_KEY` in `.env`
does not match the database — restore the matching key from `config/.env` and
restart.

## 6. Roll back

If the restored data is not what you wanted:

```bash
./scripts/freeapi-restore.sh --list
./scripts/freeapi-restore.sh --promote pre-restore-YYYYMMDD-HHMMSS.tar.gz.enc --yes
```

The pre-restore snapshot is a normal encrypted backup with the same passphrase.

## Recovery on a brand-new host

1. Clone the repository, create `.env`, and run `docker compose up -d` once so
   the volume exists (it can be empty).
2. Put the **same `ENCRYPTION_KEY`** into `.env` (`chmod 600 .env`).
3. Recreate `~/.config/freellmapi/backup.env` (or re-run
   `./scripts/dropbox-authorize.sh` with the same app and passphrase).
4. `./scripts/freeapi-restore.sh --list` → `--promote <newest> --yes`.
5. Sign in with the account that was in the backup.

## What is tested

The repository ships `scripts/freeapi-backup.test.mjs`, which runs the real
scripts against a temporary directory and a Dropbox API double:

- archive is encrypted, decrypts, and contains `data/freeapi.db` + `config/.env`
- rotation keeps exactly 7 daily copies
- a short passphrase is rejected
- upload, size verification, weekly copy and pruning follow the Dropbox API
- `--extract` restores the database byte-for-byte without touching the source
- `--promote` refuses to run without `--yes`

A full live drill was also performed: backup, delete a row, promote the backup,
row restored, `PRAGMA integrity_check` = ok, admin session still valid,
`/api/ping` 200.

## Limits

- Restoring does not migrate data forward automatically beyond what the app does
  at boot; restore a backup taken by the same or an older app version.
- Restoring a backup from a different `ENCRYPTION_KEY` requires that key; there
  is no way to decrypt provider keys without it.
- Dropbox files are only as safe as the passphrase. There is no recovery path
  without it.
