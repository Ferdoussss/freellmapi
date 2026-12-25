# Security checklist

Run this once after deployment and again after any change. Commands assume the
repository on the machine that runs the container, in the directory with
`docker-compose.yml`.

The **Status** column reflects an audit of `main` on 2026-12-25 plus the runtime
verification recorded in [FINAL_STATUS.md](FINAL_STATUS.md). "You" means the step
must be repeated on your own install.

| # | Check | How | Status |
|---|---|---|---|
| 1 | No secrets in the repo | `git grep -nIE '(gsk_[A-Za-z0-9]{40,}|sk-[A-Za-z0-9]{40,}|ghp_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}|BEGIN [A-Z ]*PRIVATE KEY)'` | Pass — no matches |
| 2 | No `.env`, database or key file tracked | `git ls-files \| grep -E '(^\|/)\.env$\|\.db$\|encryption-key'` | Pass — none |
| 3 | `.gitignore` covers secrets and backups | `grep -E '^\.env\|\.db\|encryption-key\|backups/' .gitignore` | Pass — `.env`, `*.db`, `*.db-wal`, `*.db-shm`, `.encryption-key`, `server/data/`, `backups/`, `*.tar.gz.enc` |
| 4 | Build context excludes secrets | `grep -E '^\.env$\|^\*\.db$\|^server/data$' .dockerignore` | Pass — enforced by `scripts/deployment-config.test.mjs` |
| 5 | `.env` is private | `ls -l .env` | Must be `-rw-------` (chmod 600). You |
| 6 | `ENCRYPTION_KEY` is strong and saved | `grep -c '^ENCRYPTION_KEY=[0-9a-f]\{64\}$' .env` → `1` | 64 hex chars, stored in a password manager, not in the repo |
| 7 | Encryption key never reaches the logs | `docker compose logs freellmapi \| grep -c "$(sed -n 's/^ENCRYPTION_KEY=//p' .env)"` | Must be `0`; the server installs log redaction |
| 8 | No provider key in the logs | `docker compose logs freellmapi \| grep -cE 'sk-[A-Za-z0-9]{20,}\|gsk_[A-Za-z0-9]{20,}'` | Must be `0` |
| 9 | Provider keys are encrypted at rest | `docker compose exec freellmapi node -e 'const D=require("better-sqlite3");const d=new D("/app/server/data/freeapi.db",{readonly:true});console.log(d.prepare("select encrypted_key from api_keys limit 3").all())'` | Ciphertext only. Verified: a test key stored as `0ce537…`, plaintext count `0` |
| 10 | Admin account exists | Sign-in works; `GET /api/auth/me` with the session returns your email | You |
| 11 | Setup-code window closed | `docker compose logs freellmapi \| grep -c "First-run setup code"` | The code is rejected once a user exists. You |
| 12 | Port is not public | `ss -ltnp \| grep 3001` on the host | Binds `127.0.0.1:3001` with the default `HOST_BIND` |
| 13 | HTTPS is in front | Open the dashboard over `https://` | Tailscale serve/funnel, Caddy, or Cloudflare Tunnel — never plain HTTP to the internet. You |
| 14 | Host-header guard is on | `grep '^ALLOWED_HOSTS=' .env` | Set it whenever the app is reachable by a name other than localhost |
| 15 | Proxy trust matches reality | `grep '^TRUST_PROXY=' .env` | `1` only when exactly one proxy is in front; never `true` on a directly exposed port |
| 16 | SSRF guard on | `grep '^FREEAPI_BLOCK_PRIVATE_PROVIDER_URLS=' .env` | `true` on any shared host: custom provider, proxy, and Fetch Relay URLs then cannot reach loopback, RFC1918, or metadata addresses |
| 17 | Container runs unprivileged | `docker top $(docker compose ps -q freellmapi)` (or `docker compose exec freellmapi grep -E '^Uid' /proc/1/status`) | The server process is `uid=1000`; the entrypoint starts as root only to repair volume ownership, then drops with `setpriv`. `no-new-privileges` is set in compose |
| 18 | Volume is never deleted | Your habits | Never `docker compose down -v` |
| 19 | Database persists | Restart the container, sign in again | Verified: session, unified key and encrypted provider key all survived a restart |
| 20 | Backups are encrypted before they leave | `./scripts/freeapi-backup.sh --dry-run`, then `./scripts/freeapi-restore.sh --verify <name>` | AES-256 (PBKDF2, 300k iterations) squashed into a `.tar.gz.enc`; local copies are mode 600 |
| 21 | Backups are not shared | Dropbox → backup folder → Share | No links, no shared folders. You |
| 22 | Dropbox credentials live outside the repo | `ls -l ~/.config/freellmapi/backup.env` | `-rw-------`, outside git, never inside the archive |
| 23 | Restore has been rehearsed | `./scripts/freeapi-restore.sh --promote <name> --yes` on a copy | Verified end to end: post-backup row is gone after restore, `PRAGMA integrity_check` ok |
| 24 | No unnecessary services | `docker compose ps` | One service. Caddy and Watchtower are opt-in |

## One command for the repository-side checks

```bash
npm run test:deploy            # compose, Caddyfile, Dockerfile, workflow invariants
npm run test:backup            # backup/restore scripts against a temporary directory
git grep -nIE '(gsk_[A-Za-z0-9]{40,}|ghp_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16})' || echo "no secrets"
```

## If something leaks

**A provider API key** (OpenAI, Groq, …): revoke it at the provider, create a new
one, and replace it on the **Keys** page. Stored copies are encrypted, so the
database itself does not expose it.

**The unified API key**: open **Keys → Unified API key → Regenerate**. Every
client must be updated; the old key stops working immediately.

**`ENCRYPTION_KEY`**: the one that cannot simply be replaced. Rotate it with the
procedure in
[docs/en/install/01-install.md](docs/en/install/01-install.md#rotating-the-encryption-key),
which re-encrypts existing rows. Changing it by hand makes every stored provider
key undecryptable.

**Dropbox app secret or refresh token**: revoke the app at
<https://www.dropbox.com/account/connected_apps>, create a new one, re-run
`./scripts/dropbox-authorize.sh`. Existing archives stay readable with the
passphrase.

**Backup passphrase**: re-encrypt by running a fresh backup with a new
passphrase, then delete the old archives if they are a concern. There is no way
to decrypt old archives without the old passphrase.

**Host access**: Tailscale holds the private network path. Remove the device from
the tailnet at <https://login.tailscale.com/admin/machines>, rotate the dashboard
password, and regenerate the unified key.

## Known limitations (accepted, documented)

1. The dashboard password is the only app-level factor. FreeLLMAPI has no built-in
   2FA; with Tailscale the tailnet identity is the second factor.
2. Anyone with your unlocked phone and a connected Tailscale session can open the
   dashboard. Use a device passcode and Face ID.
3. Free providers receive your prompts. Do not send secrets to a model.
4. A public Funnel URL exposes the login page to the whole internet. Prefer the
   private `tailscale serve` URL, and use a long password if you enable Funnel.
5. Backups only run while the host runs. A powered-off machine backs nothing up.
6. Losing both the host disk and the off-host backups means the data is gone.
   Losing `ENCRYPTION_KEY` means the provider keys are gone.
