# Security checklist

Run through this once after deployment and again after any change. Commands
assume the Codespace terminal at `/workspaces/freellmapi`.

Status column reflects a real audit of `main` at `49bea4e8` plus the deployment
described in [FREE_DEPLOYMENT.md](FREE_DEPLOYMENT.md).

| # | Check | How | Status |
|---|---|---|---|
| 1 | No secrets committed | `git grep -nIE '(sk-[A-Za-z0-9]{24,}|ghp_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}|BEGIN [A-Z ]*PRIVATE KEY)'` | Pass — only `.env.example` placeholders and an expired public test certificate |
| 2 | No `.env`, database or key file tracked | `git ls-files | grep -E '(^|/)\.env$|\.db$|encryption-key'` | Pass — none |
| 3 | `.gitignore` covers secrets and backups | `grep -E '^\.env|\.db|encryption-key|backups/' .gitignore` | Pass — `.env`, `*.db`, `*.db-wal`, `*.db-shm`, `.encryption-key`, `server/data/`, `backups/`, `*.tar.gz.enc` |
| 4 | `.env` is private | `ls -l .env` | Must be `-rw-------`. Created that way by the guide |
| 5 | Port is not public | Ports tab shows **Private**; or `gh codespace ports -c "$CODESPACE_NAME"` | Must be Private. Codespaces default is private; never click Public |
| 6 | App is not reachable from the internet | `ss -ltnp | grep 3001` | Binds `127.0.0.1:3001` only |
| 7 | Admin account exists | Dashboard sign-in works; `/api/auth/me` returns your email | Pass in the test deployment |
| 8 | Setup-code window closed | `docker compose logs freellmapi | grep -c "First-run setup code"` | Code is rejected after the first account exists |
| 9 | Provider keys encrypted at rest | `docker compose exec freellmapi node -e 'const D=require("better-sqlite3");const d=new D("/app/server/data/freeapi.db",{readonly:true});console.log(d.prepare("select encrypted from api_keys limit 1").get())'` | Ciphertext only, no `sk-…` strings |
| 10 | Encryption key is not in git or logs | `grep -r ENCRYPTION_KEY .env` and `docker compose logs | grep -c "$(grep ENCRYPTION_KEY .env | cut -d= -f2)"` | Key lives only in `.env`; logs must print `0` |
| 11 | No provider key in container logs | `docker compose logs freellmapi | grep -cE 'sk-[A-Za-z0-9]{20,}'` | Pass — `0` |
| 12 | SSRF guard on | `.env` has `FREEAPI_BLOCK_PRIVATE_PROVIDER_URLS=true` when the dashboard is shared | Metadata and link-local are always blocked; the flag adds loopback and RFC1918 |
| 13 | Host allowlist | `ALLOWED_HOSTS=<your-codespace>-3001.app.github.dev` (optional) | Unset means the guard is off; setting it blocks foreign Host headers |
| 14 | Dropbox app is scoped | App console → Permissions | Only `files.content.write`, `files.content.read`, `files.metadata.read` |
| 15 | Dropbox credentials outside the repo | `ls -l ~/.config/freellmapi/backup.env` | `-rw-------`, outside git, never in the backup |
| 16 | Backups are encrypted before upload | `./scripts/freeapi-restore.sh --verify <name>` | The upload is the `.enc` file; verification decrypts locally |
| 17 | Backups are not shared | Dropbox → backup folder → Share | No links, no shared folders |
| 18 | Database persists | Restart the container, sign in again | Pass — named volume `freellmapi_freellmapi-data` |
| 19 | Volume is never deleted | Your habits | Never `docker compose down -v` |
| 20 | Container runs unprivileged | `docker compose exec freellmapi id` | `uid=1000(node)`, entrypoint drops privileges |
| 21 | No unnecessary services | `docker compose ps` | One service. Watchtower and the Caddy override are opt-in and not needed here |

## If something leaks

**A provider API key** (OpenAI, Groq, …): revoke it at the provider, create a new
one, and replace it on the **Keys** page. Stored copies are encrypted, so the
database itself does not expose it.

**The unified API key**: open **Keys → Unified API key → Regenerate**. Every
client must be updated. Old key stops working immediately.

**`ENCRYPTION_KEY`**: this is the one that cannot simply be replaced. Rotate it
with the procedure in [DEPLOYMENT.md](DEPLOYMENT.md#rotating-the-encryption-key),
which re-encrypts existing rows. Do not change it by hand — stored provider keys
become undecryptable.

**Dropbox app secret or refresh token**: revoke the app at
<https://www.dropbox.com/account/connected_apps>, create a new one, re-run
`./scripts/dropbox-authorize.sh`. Existing archives stay readable with the
passphrase.

**Backup passphrase**: re-encrypt by running a fresh backup with a new
passphrase, then delete the old archives if they are a concern. There is no way
to decrypt old archives without the old passphrase.

**GitHub account**: the private port is protected by your GitHub session. Enable
2FA, review active sessions at <https://github.com/settings/sessions>, and stop
the Codespace if you suspect access.

## Known limitations (accepted, documented)

1. The dashboard password is the only app-level factor. There is no 2FA inside
   FreeLLMAPI; the GitHub layer provides the second factor for the port.
2. Anyone with your unlocked phone and GitHub session can open the dashboard.
   Use a device passcode.
3. Free providers receive your prompts. Do not send secrets to a model.
4. Backups only run while the Codespace runs; a stopped Codespace executes
   nothing.
5. A deleted Codespace deletes the volume. Dropbox copies are the safety net.
6. The Codespace image is rebuilt by GitHub; pin nothing, but re-run this
   checklist after a rebuild.
