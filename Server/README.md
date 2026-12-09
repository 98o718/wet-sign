# Wet Sign link server

A Cloudflare Worker that generates install manifests (replacing `api.palera.in`) and hosts
temporary install links for signed IPAs. Storage and link metadata live in R2 (strongly
consistent), and expired links are cleaned up by an hourly cron. Everything fits the
Cloudflare free plan:

- Workers: 100,000 requests/day
- R2: 10 GB storage, 1M writes + 10M reads/month, **free egress**
- Access (optional): up to 50 users

## What you need

1. A Cloudflare account.
2. R2 enabled in the dashboard (requires a payment method on file; the free tier is not charged).
3. Optional: a domain on Cloudflare DNS. Without one, the Worker runs on a `*.workers.dev` subdomain.
4. Node.js 18+.

## Deploy

```sh
cd Server
npm install
npx wrangler login                          # opens the browser, click Allow
npx wrangler r2 bucket create wet-sign-ipas
openssl rand -hex 32                        # generate an upload token
npx wrangler secret put UPLOAD_TOKEN        # paste the token
npx wrangler deploy
```

The deploy prints the Worker URL (`https://wet-sign-share.<account>.workers.dev`).

### Custom domain (optional)

Uncomment the `[[routes]]` block in `wrangler.toml`, set your hostname
(e.g. `share.example.com`), and run `npx wrangler deploy` again. The DNS record
and certificate are managed automatically.

## Access policy (optional, recommended)

To let only approved people open install pages:

1. Dashboard → Zero Trust → Access → Applications → Add an application → Self-hosted.
2. Application domain: your hostname, path `i/*`.
3. Policy: Allow, include the recipient emails (up to 50 on the free plan).
   Visitors get a one-time PIN by email.

Protect **only `/i/*`**. The iOS installer fetches `/m/*` and `/f/*` without a browser
and cannot complete an Access login; those paths stay protected by unguessable link IDs.
`/genPlist` must remain open — the iOS app calls it directly.

## App configuration

- **macOS**: Settings → Install link server → URL + upload token. **Share Link** then
  uploads the IPA and returns a link that expires after 24 hours.
- **iOS**: Settings → Link server → URL + upload token. The URL is also used for local
  install manifests. Leave it blank to keep using `api.palera.in` for local installs.

## Permanent apps (iOS Apps tab)

Uploads with `"permanent": true` are stored under the `meta/app:` R2 key prefix and **never expire**
(the hourly cleanup only touches temporary `meta/link:` entries). Metadata is kept in R2 rather
than KV because R2 is strongly consistent — a freshly uploaded app appears in the list immediately.

- `GET /api/apps` — public list of permanent apps (name, version, bundle ID, size, date, icon flag).
  The iOS Apps tab reads it without a token; keep it open or gate it at the network level.
- `PUT /api/links/:id/icon` (token) — attach a PNG icon (≤2 MB); served at `GET /icon/:id`,
  shown on the install page and in the Apps tab. Removed together with the app.
- Upload and delete still require the `UPLOAD_TOKEN`, so only the owner can publish or
  remove apps. Other users browse and install.
- Install pages, manifests, and files work through the same `/i/`, `/m/`, `/f/` routes.

## Configuration profiles (base64)

Both apps can export their settings as a base64 JSON profile and apply a pasted profile:

- **Full config** includes the upload token — for the owner's own devices.
- **Reader config** omits the token — for other users; applying it removes upload access.

Payload: `{"v":1,"server":"https://…","token":"…","prefix":"…","tunnelHost":"…","tunnelToken":"…"}`
(optional fields omitted). Applying a profile replaces the current server settings.

## Named tunnel (optional, macOS only)

An alternative to the server when you do not want to store IPAs in R2. The Mac serves
the IPA itself through a stable hostname; the link works while the Mac is online.

1. Dashboard → Zero Trust → Networks → Tunnels → Create a tunnel → Cloudflared.
2. Copy the tunnel token.
3. Public hostname: e.g. `share.example.com`, service `http://localhost:8765`.
4. macOS Settings → Cloudflare tunnel → hostname + token.

With no server and no named tunnel configured, **Share Link** falls back to a temporary
random `*.trycloudflare.com` quick tunnel.

## Limits and behavior

- Links expire after 24 hours (`LINK_TTL_HOURS`); the cron deletes expired IPAs hourly.
- Single IPA limit: 2 GB (`MAX_IPA_BYTES`). Files up to 64 MB upload in one request;
  larger files use 32 MB chunks (R2 multipart). The Workers free plan caps a single
  request body at 100 MB, which is why chunks stay at 32 MB.
- Uploads require the `UPLOAD_TOKEN`; downloads are open to anyone with the link.
- Local `wrangler dev` simulates R2 without multipart support, so the chunked path can
  only be exercised against a deployed Worker.

## Local development

```sh
printf 'UPLOAD_TOKEN=dev-token\n' > .dev.vars
npx wrangler dev
```
