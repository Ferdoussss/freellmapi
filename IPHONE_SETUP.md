# iPhone setup, from Safari

You will end up with a home-screen icon that opens the FreeLLMAPI dashboard over
HTTPS, and a unified API key you can paste into any iOS app that accepts a
custom OpenAI-compatible endpoint.

This assumes the server is already running on an always-on computer. If it is
not, follow [FREE_DEPLOYMENT.md](FREE_DEPLOYMENT.md) first (about 20 minutes,
no card, no Codespaces). You only need the hostname it ends with, for example
`https://llm-box.tailnet-abcde.ts.net`.

## 1. Install Tailscale on the iPhone (skip for a public URL)

Free path — private URL:

1. Open the App Store, install **Tailscale**.
2. Sign in with the same account you used on the host.
3. Turn the VPN switch **on**. A "VPN" badge appears in the status bar.

If you used `tailscale funnel` for a public URL instead, skip this step: the URL
works anywhere, no VPN.

## 2. Open the dashboard

1. In **Safari**, type the URL (the `https://` part matters):
   `https://llm-box.tailnet-abcde.ts.net`
2. The first visit is the sign-in page. If no account exists yet, it is the
   setup form and it asks for the one-time code shown in the server log on the
   host (`docker compose logs freellmapi | grep "First-run setup code"`).
3. Enter your email and a long password (12+ characters; it is the only app-level
   factor). Tap **Create account**.

The setup code is single-use and never needed again. Do not write it in a note
that syncs to places you do not control.

## 3. Add it to the home screen

1. Tap the **Share** button (square with an arrow).
2. Scroll and tap **Add to Home Screen**.
3. Name it `FreeLLMAPI` and tap **Add**.

You now have an app-like icon. Sessions last 30 days; if it asks you to sign in
again, that is normal.

## 4. Get your unified API key

1. In the dashboard, open **Keys**.
2. Add provider keys for the free tiers you have — or use the keyless providers
   as they are; the router works with no keys at all.
3. Open **Keys → Unified API key** and tap **Copy**.

That key looks like `freellmapi-…`. It is the only credential client apps need.
Treat it like a password: anyone who has it can spend your free provider quota.
If it leaks, tap **Regenerate** — the old key stops working immediately.

## 5. Try it before wiring up apps

The dashboard has a **Playground** page: pick `auto`, type a message, send. If
that works, the router, providers and streaming path all work.

If the Playground returns `429`, the free quota of the chosen providers is
temporarily used up — wait for `retryAtMs`, or add another provider key. A `502`
that says all provider keys failed authentication means every configured key is
invalid.

## 6. Use it from iOS apps

Any app with a "custom OpenAI-compatible endpoint" setting takes the same three
values:

| Setting | Value |
|---|---|
| Base URL | `https://llm-box.tailnet-abcde.ts.net/v1` |
| API key | the `freellmapi-…` key you copied |
| Model | `auto` (or a specific id from `/v1/models`) |

- The base URL always ends in `/v1`. Some apps want the full
  `…/v1/chat/completions`; both forms are covered in
  [API_INTEGRATION.md](API_INTEGRATION.md).
- `auto` lets the router pick the best available model and fail over. Picking a
  concrete model id pins it and loses automatic fallback for that request.

With Tailscale, the phone must have the Tailscale VPN switch on while using the
app. That is what keeps the URL private.

### Quick check from the phone

Any small HTTP client (for example the free "HTTPBot" or "a-Shell") can prove the
endpoint works:

```
GET https://llm-box.tailnet-abcde.ts.net/api/ping
```

Expected body: `{"ok":true,...}`-style JSON with status 200. It needs no key.

## 7. Security habits that matter here

- Keep the dashboard URL private. With Funnel (public URL) the login page is
  internet-facing, so the password is the only wall — make it long.
- Turn on the iPhone passcode and Face ID. Anyone holding an unlocked phone with
  Tailscale connected can open the dashboard.
- Do not share the unified key. Regenerate it if it appears in a screenshot, a
  chat, or a repository.
- Free providers see your prompts. Do not paste passwords, keys, or personal
  data into a model.

## Troubleshooting

| Symptom | Fix |
|---|---|
| "Safari cannot open the page" | Tailscale VPN is off, or the host is asleep. `tailscale status` on the host |
| "Not secure" warning | You used `http://`. Use the `https://…ts.net` URL Tailscale serves |
| Login loop / cookie not saved | Leave Private Browsing; Safari must be able to store cookies |
| `403 Invalid Host header` | `ALLOWED_HOSTS` on the host does not include the exact hostname |
| `401` from the API in an app | The app has a stale or truncated key. Copy it again |
| App works in Playground, fails elsewhere | The app appended `/chat/completions` to a base URL that already had `/v1` — see [API_INTEGRATION.md](API_INTEGRATION.md#base-url-shapes) |
| Slow first response | The router is failing over past a rate-limited provider; later requests reuse the healthy one |
