# Encrypted Dropbox backups

Your database and configuration leave the machine only as an AES-256 encrypted
archive, uploaded to a private Dropbox folder. Dropbox never sees a plaintext
database, and provider API keys never travel unencrypted.

## What is in a backup

| Item | Why |
|---|---|
| `data/freeapi.db` | Consistent SQLite snapshot taken with SQLite's online backup API inside the running container |
| `config/.env` | `ENCRYPTION_KEY`, port, host bind — everything needed to decrypt the keys in the database |
| `MANIFEST.txt` | Timestamp, host, app commit, database SHA-256 and size |
| Any other files in the data volume | Attachments or sidecars from older versions |

The archive is a `.tar.gz` encrypted with `openssl enc -aes-256-cbc -pbkdf2`
(300,000 iterations, random salt) using your **backup passphrase**. The upload is
verified by comparing byte sizes with Dropbox, and every archive is decrypted and
unpacked locally before it is uploaded, so a broken backup fails loudly instead
of silently.

## Two secrets, kept apart

1. **Backup passphrase** — encrypts the archives. Without it the Dropbox files
   are noise.
2. **Dropbox refresh token** — lets the script upload.

Keep both in a password manager, and keep the passphrase somewhere that is not
Dropbox (paper, a second password manager, an encrypted note). If you store the
passphrase only inside Dropbox and lose access to the account, the backups die
with it. The backup itself deliberately does **not** contain the Dropbox
credentials.

## 1. Create a Dropbox app (free, no card)

On iPhone Safari:

1. Open <https://www.dropbox.com/developers/apps> → **Create app**.
2. Choose **Scoped access**.
3. Choose the access type:
   - **App folder** (recommended, least privilege): the app can only touch its
     own folder. In Dropbox it appears as `Apps/<your app name>/`.
   - **Full Dropbox**: needed only if you insist on the exact path
     `/Apps/FreeLLMAPI-Backups`.
4. Name it (for example `FreeLLMAPI-Backups`) and create it.
5. Open the **Permissions** tab and tick:
   - `files.content.write`
   - `files.content.read`
   - `files.metadata.read`
6. Press **Submit**.
7. Open the **Settings** tab and copy the **App key** and **App secret**.

Path setting:

| Access type | `DROPBOX_BACKUP_DIR` |
|---|---|
| App folder | `/FreeLLMAPI-Backups` (shows up as `Apps/<app name>/FreeLLMAPI-Backups`) |
| Full Dropbox | `/Apps/FreeLLMAPI-Backups` (default) |

## 2. Authorize once

In the Codespace terminal:

```bash
cd /workspaces/freellmapi
./scripts/dropbox-authorize.sh
```

It asks for the app key, the app secret (hidden), prints an authorization URL,
and asks for the code Dropbox shows after you press **Allow**. Then it asks for a
backup passphrase twice (hidden, 16+ characters) and writes:

```
~/.config/freellmapi/backup.env      (mode 600, outside the repository)
```

If you use the App folder access type, add one line to that file:

```bash
export DROPBOX_BACKUP_DIR='/FreeLLMAPI-Backups'
```

Check it:

```bash
./scripts/dropbox-authorize.sh --check
```

Expected: `OK: credentials work …`. Nothing secret is printed.

## 3. First manual backup

```bash
./scripts/freeapi-backup.sh
```

Expected output ends with:

```
uploaded and verified: /Apps/FreeLLMAPI-Backups/daily/freellmapi-YYYYMMDD-HHMMSS.tar.gz.enc
```

Local copies also land in `~/freellmapi-backups/` (mode 700). List what is in
Dropbox:

```bash
./scripts/freeapi-restore.sh --list
```

Useful flags:

| Command | Effect |
|---|---|
| `./scripts/freeapi-backup.sh` | daily backup, upload, prune |
| `./scripts/freeapi-backup.sh --weekly` | daily backup plus a copy in `weekly/` |
| `./scripts/freeapi-backup.sh --local-only` | no Dropbox, keep local copies |
| `./scripts/freeapi-backup.sh --dry-run` | build, encrypt and verify, upload nothing |

## 4. Automatic backups (and when they can run)

GitHub Codespaces is not a server. **Cron only runs while the Codespace is
running.** When it is stopped, nothing executes — not cron, not Docker, not the
app. There is no free way to run code inside a stopped Codespace; any claim
otherwise would be false.

What works:

- A daily cron job that runs whenever the Codespace happens to be running at
  that time.
- A backup before you stop working (recommended habit).
- The in-app **Backups** page for an on-demand dump.

Set it up once:

```bash
sudo service cron start
crontab -e
```

Add (adjust the hour if you like):

```
PATH=/usr/local/bin:/usr/bin:/bin
17 3 * * 1-6  cd /workspaces/freellmapi && ./scripts/freeapi-backup.sh        >> ~/freellmapi-backups/cron.log 2>&1
17 3 * * 0    cd /workspaces/freellmapi && ./scripts/freeapi-backup.sh --weekly >> ~/freellmapi-backups/cron.log 2>&1
```

The second line replaces the daily run on Sundays, so you get one backup per day
and one weekly copy per week, not two.

If `pgrep cron` prints nothing after `sudo service cron start`, the image has no
cron daemon. Use the same commands manually, or keep a small loop running while
you work:

```bash
nohup bash -c 'while true; do sleep 3600; /workspaces/freellmapi/scripts/freeapi-backup.sh; done' \
  >> ~/freellmapi-backups/loop.log 2>&1 &
```

Rotation: 7 daily and 4 weekly archives are kept; older ones are deleted in both
Dropbox and the local folder. Failures exit non-zero, print a reason, and appear
in `~/freellmapi-backups/cron.log`.

## 5. Verify a backup without restoring it

```bash
./scripts/freeapi-restore.sh --verify freellmapi-20261219-215545.tar.gz.enc
```

This downloads it (if needed), checks the `.sha256` sidecar, decrypts it and
unpacks the listing. Success prints `verified: … decrypts and unpacks`.

## 6. Security rules

- `backup.env` is mode 600 and outside the repo. Never commit it.
- Never upload a plaintext `.tar.gz`; the script always encrypts first.
- Never create Dropbox sharing links for the backup folder.
- Never paste the passphrase, app secret, or refresh token into chat, issues, or
  screenshots.
- If the app secret or refresh token leaks: revoke the app at
  <https://www.dropbox.com/account/connected_apps>, create a new one, re-run
  `dropbox-authorize.sh`. Old backups stay readable with the passphrase.
- If the passphrase leaks: change it and re-run one backup. Old archives remain
  decryptable with the old passphrase, so delete them if that matters.

## Troubleshooting

| Message | Cause | Fix |
|---|---|---|
| `Dropbox refused the refresh token` | App deleted, revoked, or permissions changed | Re-run `./scripts/dropbox-authorize.sh` |
| `insufficient_scope` | Missing `files.content.write` / `files.metadata.read` | Fix the Permissions tab, press Submit, re-authorize |
| `path/not_found` | Folder does not exist yet | The script creates it; check `DROPBOX_BACKUP_DIR` matches the access type |
| `upload verification failed: remote size …` | Truncated upload | Re-run; check free Dropbox space |
| `integrity check failed: the archive cannot be decrypted` | Wrong `BACKUP_PASSPHRASE` | Restore the correct passphrase from your password manager |
| `container for service 'freellmapi' is not running` | App stopped | `docker compose up -d` |
