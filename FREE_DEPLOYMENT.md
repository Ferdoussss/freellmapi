# Free deployment on GitHub Codespaces (iPhone only)

Everything here uses GitHub's free allowance. No card, no paid plan, no public
port. The whole setup is one terminal session and a browser tab.

> Verified against `main` at `49bea4e8` (FreeLLMAPI 0.16.78). Docker, health
> checks, the dashboard, the unified key and the OpenAI endpoint were exercised
> in a real deployment; the exact numbers below come from that run.

## What you get

- FreeLLMAPI running in a private Codespace.
- A private HTTPS URL only your GitHub account can open.
- A SQLite database on a Docker volume that survives restarts.
- Encrypted Dropbox backups (see [DROPBOX_BACKUP_GUIDE.md](DROPBOX_BACKUP_GUIDE.md)).

## 0. Know the limits first

| Thing | Free allowance | What it means here |
|---|---|---|
| Codespaces compute | 120 core-hours/month on GitHub Free | A 2-core machine runs 60 hours/month |
| Codespaces storage | 15 GB-month | The image plus a small database is well under 1 GB |
| Idle stop | after 30 minutes by default | The app stops; the volume survives |
| Inactivity deletion | after 30 days by default | A deleted Codespace takes the volume with it — that is what backups are for |
| Port visibility | **private by default** | Only your signed-in GitHub account can open it |

Check your own usage any time at <https://github.com/settings/billing> → Codespaces.
Nothing in this guide enables billing.

## 1. Create the Codespace (iPhone Safari)

1. Open `https://github.com/Ferdoussss/freellmapi` in Safari.
2. Tap the green **Code** button → **Codespaces** tab → **Create codespace on main**.
3. If asked for a machine type, pick **2-core** (the smallest is fine; 2-core is
   the best balance). Do not pick a larger machine — it burns the allowance
   faster.
4. Wait for VS Code in the browser to load (a minute or two).

If a Codespace already exists, open it from the same menu (**Code → Codespaces**)
instead of creating another one.

## 2. Start FreeLLMAPI

In the Codespace, open the terminal (menu **≡ → Terminal → New Terminal**) and
paste this block once:

```bash
cd /workspaces/freellmapi
[ -f .env ] || {
  printf 'ENCRYPTION_KEY=%s\nPORT=3001\nHOST_BIND=127.0.0.1\n' "$(openssl rand -hex 32)" > .env
  chmod 600 .env
}
docker compose up -d
docker compose ps
```

- `HOST_BIND=127.0.0.1` keeps the port on loopback. GitHub's forwarder reaches it
  from inside the Codespace, so you do **not** need `0.0.0.0`.
- `ENCRYPTION_KEY` is generated once and never printed. It is what decrypts your
  provider keys; back it up (step 5).

Wait for `healthy`, then check:

```bash
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3001/api/ping   # 200
```

## 3. Open the private URL

1. Open the **Ports** tab next to Terminal.
2. Find port **3001**. The Visibility column must say **Private**. If it says
   Public, tap the row's `…` menu → **Port Visibility → Private**.
3. Tap the globe/forwarded-address icon to open
   `https://<codespace-name>-3001.app.github.dev`.

That URL only works while you are signed in to GitHub, from any device,
including Safari on iPhone. Do not share it; do not switch it to Public.

Tip: **Share → Add to Home Screen** gives you a one-tap icon.

## 4. Create the administrator account

The first visit asks for a one-time setup code. Read it in the terminal:

```bash
docker compose logs freellmapi | grep "First-run setup code"
```

Enter that code with your email and a long password. The code stops being
accepted once the account exists. Never paste the code into a file, an issue, or
a chat.

If the form does not ask for a code, you are already on loopback and the account
is created directly.

## 5. Configure providers and get your key

1. **Keys** → add provider keys for the free tiers you have. Seven providers
   (aihorde, aisense, halx, keenable, kilo, ovh, parallel) work with no key at
   all, so the router is usable immediately.
2. **Models** → choose a routing strategy, or drag models in Manual mode.
3. **Keys → Unified API key** → copy. This is the only credential your apps need.

Test it from the terminal, pasting the key you just copied:

```bash
curl http://127.0.0.1:3001/v1/chat/completions \
  -H "Authorization: Bearer freellmapi-..." \
  -H 'Content-Type: application/json' \
  -d '{"model":"auto","messages":[{"role":"user","content":"hello"}]}'
```

Free providers rate-limit. A `429` with `retryAtMs` means the free quota is
temporarily used up, not that the install is broken.

## 6. Start, stop, restart

```bash
docker compose ps                 # status
docker compose logs -f freellmapi # live logs (Ctrl-C to leave)
docker compose restart freellmapi # restart
docker compose down               # stop (keeps the data volume)
docker compose up -d              # start again
```

Never run `docker compose down -v`: the `-v` deletes the database volume.

## 7. Keep it free

- Stop the Codespace when you are done: **≡ → Codespaces → Stop Current Codespace**
  (or let it idle out after 30 minutes).
- One Codespace is enough. Delete old ones you no longer use.
- Do not upgrade the machine type.
- Check usage at <https://github.com/settings/billing>.

## 8. What survives what

| Event | Database | `.env` | Dropbox backups |
|---|---|---|---|
| Container restart / rebuild | yes | yes | yes |
| Codespace stop / start | yes | yes | yes |
| `docker compose down` | yes | yes | yes |
| Codespace **deleted** or expires | **no** | no | yes |
| `docker compose down -v` | **no** | yes | yes |

The database lives on the Docker volume `freellmapi_freellmapi-data`. A deleted
Codespace removes it, which is exactly why the Dropbox backups exist.

## 9. Moving to a new Codespace

1. Create a new Codespace on `main`.
2. Recreate `.env` with the **same** `ENCRYPTION_KEY` you saved (a different key
   cannot decrypt the provider keys in the restored database).
3. Follow [RESTORE_GUIDE.md](RESTORE_GUIDE.md) to pull the latest Dropbox backup.
4. Start the app and confirm your account and keys are back.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `docker: command not found` | Rare image mismatch | Rebuild the Codespace (**≡ → Codespaces → Rebuild**), Docker is part of the default image |
| Port 3001 shows "Public" | Manual change | Set it back to Private in the Ports tab |
| Page loads but login fails | Cookies blocked in private mode | Use a normal Safari tab, not Private Browsing |
| `502` from the forwarded URL | Container not running | `docker compose ps`, then `docker compose up -d` |
| `429` from `/v1` | Free provider quota | Wait for `retryAtMs`, or add another provider key |
| Codespace keeps stopping | 30-minute idle timer | Expected; the volume and backups keep the data |
