# Free, persistent deployment (no Codespaces, no card)

FreeLLMAPI is one Node process with a SQLite file. That shape rules out most
"free" cloud tiers: they either sleep, wipe the filesystem on redeploy, or ask
for a card before the free allowance starts.

This guide is the honest version. It gives you a permanent HTTPS endpoint on
infrastructure that costs nothing and needs no payment details, by running the
official fork image on a computer you already own and putting a free Tailscale
URL in front of it. If you have no always-on computer, see
[the last section](#if-you-have-no-always-on-computer) — there is no qualifying
free cloud host today, and that section says why.

Related: [IPHONE_SETUP.md](IPHONE_SETUP.md) for the phone,
[API_INTEGRATION.md](API_INTEGRATION.md) for client apps,
[DEPLOYMENT.md](DEPLOYMENT.md) for the production reference,
[FINAL_STATUS.md](FINAL_STATUS.md) for what was verified.

## What you need

| Item | Why | Cost |
|---|---|---|
| An always-on computer: old laptop, mini PC, Raspberry Pi 4/5 (4 GB+), NAS, or a home server | Runs the container 24/7 | $0 if you own it |
| Docker Engine + Compose plugin | Runs the published image | $0 |
| A Tailscale account (free "Personal" plan: up to 3 users, unlimited devices) | Permanent HTTPS URL, no domain, no open ports | $0, no card |
| iPhone with Safari and the Tailscale app | Client | $0 |

The app needs roughly 300 MB of RAM and well under 1 GB of disk. Power draw is
the only ongoing cost (a Pi is ~1–3 W).

## 1. Install Docker on the host

Debian/Ubuntu/Raspberry Pi OS:

```bash
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker "$USER"   # log out and back in afterwards
```

The official convenience script is the vendor's documented install path
(<https://docs.docker.com/engine/install/>). If you prefer packages, follow that
page instead. Windows/macOS: install Docker Desktop.

## 2. Get the code and the encryption key

```bash
git clone https://github.com/Ferdoussss/freellmapi.git
cd freellmapi

ENCRYPTION_KEY="$(openssl rand -hex 32)"   # 64 hex chars, encrypts provider keys
cat > .env <<EOF
ENCRYPTION_KEY=$ENCRYPTION_KEY
PORT=3001
HOST_BIND=127.0.0.1
FREELMAPI_IMAGE=ghcr.io/ferdoussss/freellmapi:main
EOF
chmod 600 .env
```

- Save `ENCRYPTION_KEY` in a password manager now. Without it, stored provider
  keys cannot be decrypted and must be re-entered.
- `HOST_BIND=127.0.0.1` keeps the app off the network. Tailscale reaches it from
  the same machine, so nothing else needs to be exposed.
- `FREELMAPI_IMAGE` pins the fork image. The fork publishes `:main` and an
  immutable `:sha-<commit>` tag — pin the `sha-` tag if you want reproducible
  upgrades.

Never commit `.env`. It is already in `.gitignore`.

## 3. Start it

```bash
docker compose up -d
docker compose ps                    # wait for (healthy)
curl -fsS http://127.0.0.1:3001/api/ping && echo " ok"
```

Open `http://127.0.0.1:3001` **on that machine** and create the dashboard
account. From any other device the sign-up form asks for the one-time setup
code, which is in the log:

```bash
docker compose logs freellmapi | grep "First-run setup code"
```

The code stops working once the first account exists. Never paste it into a
file, an issue, or a chat.

Then, in the dashboard:

1. **Keys** — add provider keys for the free tiers you have. Several providers
   (aihorde, aisense, classifierdev, halx, keenable, kilo, ovh, parallel, tanod)
   work with no key at all, so the router is useful immediately.
2. **Models** — pick a strategy, or drag models in Manual mode for a fixed
   fallback order.
3. **Keys → Unified API key** — copy it. This is the only credential client apps
   need, and it is never written to the logs.

## 4. Permanent HTTPS URL with Tailscale (free, no card)

Install Tailscale on the host:

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
tailscale status --json | grep -o '"DNSName": *"[^"]*"'
```

The `DNSName` is your permanent name, e.g. `llm-box.tailnet-abcde.ts.net`.

In the Tailscale admin console, open **DNS** and enable **HTTPS Certificates**.
Then pick one:

**A. Private URL (recommended).** Only devices signed into your tailnet can open
it. Install the Tailscale app on the iPhone and sign in with the same account.

```bash
sudo tailscale serve --bg 3001
```

You now have `https://llm-box.tailnet-abcde.ts.net` with a real certificate,
reachable from your phone anywhere, and unreachable from the public internet.

**B. Public URL.** Anyone with the link can reach the port; the dashboard still
requires the password you set, and the API still requires the unified key.

```bash
sudo tailscale funnel --bg 3001
```

Funnel is free on all plans (beta), and terminates TLS at Tailscale. It only
proxies to the local port, so the app itself stays on loopback. When you use the
public URL, also set the hostname so the host-header guard is on:

```bash
echo 'ALLOWED_HOSTS=llm-box.tailnet-abcde.ts.net' >> .env
docker compose up -d
```

Both commands survive reboots once the daemon is enabled:

```bash
sudo systemctl enable --now tailscaled
```

Inspect or stop what is being served:

```bash
tailscale serve status
sudo tailscale serve --https=443 off     # public URL instead: sudo tailscale funnel --https=443 off
```

Tailscale terminates TLS in front of the app, so the app sees one forwarded hop.
With `TRUST_PROXY=1` it reports real client IPs and keeps the setup-code gate for
remote callers:

```bash
echo 'TRUST_PROXY=1' >> .env && docker compose up -d
```

### Already own a domain, or have a public IP?

- **Domain + Caddy:** point an `A` record at the host, open 80/443, set
  `FREELMAPI_DOMAIN=llm.example.com`, and run
  `docker compose -f docker-compose.yml -f docker-compose.caddy.yml up -d`.
  Caddy obtains and renews the certificate. See
  [DEPLOYMENT.md](DEPLOYMENT.md#5-https).
- **No domain, public IP:** `sslip.io` / `nip.io` resolve
  `192-0-2-10.sslip.io` to `192.0.2.10` for free, and Caddy can obtain a Let's
  Encrypt certificate for that name. Your public IP must be static and inbound
  80/443 must be open.

## 5. Keep it running

```bash
docker compose ps                    # status
docker compose logs -f freellmapi    # live logs, Ctrl-C to leave
docker compose restart freellmapi    # restart
docker compose down                  # stop, keeps the data volume
docker compose up -d                 # start again
```

- The compose file sets `restart: unless-stopped`, so the container comes back
  after a reboot or a crash.
- Upgrade: `docker compose pull && docker compose up -d`. Volumes and `.env` stay.
- **Never** run `docker compose down -v`. The `-v` deletes the database volume.
- The image ships a `HEALTHCHECK` on `/api/ping`; `docker ps` shows `(healthy)`.

## 6. Backups (do this before you need them)

Two layers, both free:

1. **Automatic encrypted database copies** — set a target in `.env`:

   ```bash
   FREEAPI_DB_BACKUP_PATH=/app/server/data/freellmapi.db.backup
   FREEAPI_DB_BACKUP_KEY=<separate 64-hex key, or omit to reuse ENCRYPTION_KEY>
   FREEAPI_DB_BACKUP_INTERVAL_MS=300000
   ```

   The server writes an encrypted copy on that interval and restores from it on
   boot if the database is missing.

2. **Encrypted off-host archives** — Dropbox costs nothing and keeps a copy off
   the machine: [DROPBOX_BACKUP_GUIDE.md](DROPBOX_BACKUP_GUIDE.md), restore in
   [RESTORE_GUIDE.md](RESTORE_GUIDE.md).

A backup on the same disk is not a backup. Copy it off the host, and rehearse one
restore before you trust it.

## 7. What survives what

| Event | Database | `.env` | Off-host backups |
|---|---|---|---|
| Container restart / rebuild | yes | yes | yes |
| Host reboot | yes | yes | yes |
| `docker compose down` | yes | yes | yes |
| `docker compose down -v` | **no** | yes | yes |
| Disk failure / lost host | **no** | **no** | yes |

The database lives in the named volume `freellmapi_freellmapi-data`. `.env`
holds `ENCRYPTION_KEY`, so back it up separately from the database.

## 8. Why not a free cloud host?

Checked against each provider's own documentation on 2026-12-25. A service is
only listed as viable if it gives **persistent disk + always-on container +
HTTPS** with **no card and no expiring credit**.

| Provider | What their docs say | Verdict |
|---|---|---|
| Your own hardware | — | **Works.** $0, no card, no limits |
| Oracle Cloud Always Free | "We use your … credit/debit card information for account setup and identity verification"; prepaid/virtual cards are rejected | Fails: card required |
| Google Cloud free tier | Requires a billing account with a card | Fails: card required |
| AWS / Azure free tiers | Require a card, and the free window expires | Fails: card + expiry |
| Northflank free | "$20/mo of resources", card verified at signup | Fails: card required |
| Render free web service | "Free web services … cannot" attach a persistent disk | Fails: SQLite is wiped |
| Koyeb free | Their plan data marks the free and eNano instances `volumes_enabled: false` | Fails: no persistent volume |
| Railway | Trial credit, then paid | Fails: expires |
| Fly.io | Card required; $5/month allowance once the card is on file | Fails: card required |
| Hugging Face Spaces | Docker runs, persistent storage is a paid add-on | Fails: disk not free |
| Cloudflare Containers | Paid product | Fails: not free |
| GitHub Codespaces | A dev box that stops when idle and is deleted after 30 days by default; not a server | Fails: not persistent, and excluded by requirement |

Two consequences worth stating plainly:

- Tailscale (including Funnel) is a **network path**, not a host. It makes the
  machine you own reachable over HTTPS for free. It does not run your container.
- If you accept a card for identity verification, Oracle Cloud Always Free is the
  one cloud shape that would fit (ARM Ampere A1, 200 GB block volume, no charge
  while you stay inside the Always Free limits). This project did not enable
  billing or create such an account.

## If you have no always-on computer

Then, as of 2026-12-25, there is no free host that satisfies persistent Docker +
persistent SQLite + HTTPS + no card. The options, in order of honesty:

1. **Use a spare machine you already have.** A 2015 laptop or a 4 GB Pi is
   enough. This is the only genuinely free, permanent option.
2. **Relax the card rule** and use Oracle Cloud Always Free (verify the current
   terms yourself before signing up).
3. **Accept a disposable host** (Render/Fly trial, Codespaces) knowing the
   database dies with it — only the encrypted Dropbox archives survive.

The repository-side work is complete either way; nothing here depends on a paid
plan, a domain, or a public IP.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Page unreachable from the phone | Tailscale not connected on the phone, or `serve` is not running | `tailscale status`, `tailscale serve status` |
| `403 Invalid Host header` | `ALLOWED_HOSTS` does not list the name you used | Add the exact hostname (no `https://`, no trailing slash) |
| Sign-up asks for a code | Request is not loopback | Read it from `docker compose logs`; it disappears after the first account |
| `ENCRYPTION_KEY` error on start | Missing or not 64 hex chars | Regenerate into `.env` — a new key cannot read old provider keys |
| Provider keys show as undecryptable | Key changed, or DB restored without its key | Restore the original key, or re-enter the provider keys |
| Container healthy but API returns 401 | Wrong unified key | Copy it again from **Keys → Unified API key** |
| `429` from `/v1` | Free provider quota | Wait for `retryAtMs`, or add another provider key |
| `502` "All provider keys failed authentication" | Only invalid keys configured | Remove the bad key or add a working one |
