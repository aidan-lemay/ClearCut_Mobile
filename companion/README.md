# Clearcut Web

Clearcut Web is a self-hosted web companion for Clearcut Mobile. Run it in Docker Compose behind nginx; it has no frontend build step and one server dependency, `web-push`.

## Documentation map

Use this map to choose the section that matches your task.

| Reader intent | Section | Use it for |
|---|---|---|
| Learn by doing | [Tutorials](#tutorials) | Deploy the companion with Docker Compose |
| Complete a task | [How-to guides](#how-to-guides) | Add nginx, manage accounts and aliases, and configure Web Push |
| Look up a fact | [Reference](#reference) | Check capabilities, environment variables, and limits |
| Understand the design | [Explanation](#explanation) | Learn the security model and architecture |

## Tutorials

Follow this tutorial to start the companion with Docker Compose.

### Deploy with Docker Compose

Deploy the companion with Docker and Docker Compose; add nginx for a domain name or HTTPS.

From this folder, run:

```bash
docker compose up -d --build
docker compose logs -f
```

The app listens on `127.0.0.1:8081`. Confirm it is running:

```bash
curl http://127.0.0.1:8081/healthz
```

Expected output: `{"ok":true,"version":"..."}`. Data is kept in the `companion-data` volume at `/data/companion.json`.

## How-to guides

Use these guides to add the companion to an existing deployment and manage its data.

### Add to an existing Compose file

Add the companion as a service in your existing Compose file. Set `build.context` to the `companion` folder, relative to that Compose file or as an absolute path.

```yaml
services:
  clearcut-web:
    build:
      context: ./companion
    image: clearcut-web
    container_name: clearcut-web
    restart: unless-stopped
    expose:
      - "8081"
    volumes:
      - clearcut-web-data:/data
    environment:
      PORT: "8081"
      # Set only when nginx or another proxy is in front.
      TRUST_PROXY: "1"
      # Uncomment when nginx serves HTTPS.
      # COOKIE_SECURE: "1"
      # Set to 0 to turn account creation off.
      # ALLOW_REGISTRATION: "0"
      # Web Push contact for VAPID.
      # VAPID_SUBJECT: "mailto:you@example.com"
      # Set a strong password to enable /admin.
      ADMIN_PASSWORD: "${ADMIN_PASSWORD:-}"

volumes:
  clearcut-web-data:
```

Deploy the service:

```bash
docker compose up -d --build clearcut-web
docker compose logs -f clearcut-web
```

Use `expose` when nginx runs in the same Compose file or on the same Docker network. If nginx runs on the host, replace `expose` with:

```yaml
    ports:
      - "127.0.0.1:8081:8081"
```

If nginx belongs to a different Compose project, attach both services to a shared external network. If the Compose file is outside this repository, use the full path to `ClearCut_Mobile/companion` for `build.context`.

### Serve through nginx

Copy `nginx.conf.example` into your nginx configuration. The proxy MUST forward the required headers and MUST NOT buffer the live stream.

#### nginx on the Docker host

Use the host port mapping shown above, then add this server block:

```nginx
server {
    listen 80;
    server_name clearcut.example.com;
    client_max_body_size 1m;

    location / {
        proxy_pass http://127.0.0.1:8081;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 3600s;
    }
}
```

#### nginx in Docker

Put nginx and `clearcut-web` on the same Docker network and use the service name. Docker DNS resolves on each request, so nginx finds a rebuilt container.

```nginx
server {
    listen 80;
    server_name clearcut.example.com;
    client_max_body_size 1m;

    location / {
        resolver 127.0.0.11 valid=10s;
        set $clearcut_web http://clearcut-web:8081;
        proxy_pass $clearcut_web;

        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_buffering off;
        proxy_cache off;
        proxy_read_timeout 3600s;
    }
}
```

`proxy_buffering off` keeps call audio events from arriving late. Set `TRUST_PROXY=1` so login limits and cookie security see the real client.

#### HTTPS

Terminate TLS in nginx. Add `listen 443 ssl` and your certificate settings, then set `COOKIE_SECURE=1` in the Compose environment. Alternatively, keep `COOKIE_SECURE=auto` and make sure nginx sends `X-Forwarded-Proto`.

### Manage accounts

Use the admin CLI to list, search, reset, and delete accounts. The CLI talks to a local Unix socket, so the companion MUST be running. The socket is not reachable over the network.

| Command | Action |
|---|---|
| `node admin.js list` | List users, creation dates, favorites, and sessions |
| `node admin.js search <text>` | Search usernames and IDs |
| `node admin.js passwd <username\|id>` | Set a password, sign out sessions, and remove notification devices |
| `node admin.js delete <username\|id>` | Delete the user, favorites, sessions, rules, and devices |

Delete asks for confirmation. Add `--yes` to skip it. Passwords use a hidden prompt; `--password-stdin` reads one from stdin for scripts.

Run the commands from this folder:

```bash
node admin.js list
node admin.js search aidan
node admin.js passwd aidan
node admin.js delete aidan
```

In Docker, replace `clearcut-companion` if your container has another name:

```bash
docker exec -it clearcut-companion node admin.js list
docker exec -it clearcut-companion node admin.js passwd aidan
```

The admin socket is created at `/data/admin.sock` with mode `0600`. Set `ADMIN_SOCKET=off` to disable it. A password reset signs the user out everywhere and removes their notification devices. Rules and favorites stay.

### Alias admin

Set `ADMIN_PASSWORD` in the Compose environment, then rebuild:

```bash
docker compose up -d --build
```

Open `/admin` on the companion site. The page is not linked from the app. If `ADMIN_PASSWORD` is empty, `/admin` and `/api/admin/*` return 404. Admin sessions last 12 hours and are kept in memory, so restarting the container signs you out.

Manual aliases are stored per system in `companion.json`. Add rows by hand, or import CSV or JSON. Import replaces the selected system's table.

CSV:

```csv
id,alias
2271217,AMR17
2241020,454
```

JSON:

```json
{
  "aliases": {
    "2271217": "AMR17",
    "2241020": "454"
  }
}
```

Web call cards load `/api/aliases?system=<id>` and show manual aliases before the Clearcut OTA alias:

```text
Manual - OTA (ID 2271217)
Manual (ID 2271217)
OTA (ID 2271217)
```

The mobile app fetches the same endpoint and caches each system's table in local storage. The default base URL is `https://clearcut.k5doc.tech`. Override it at build time when the companion moves:

```bash
flutter build apk --release --dart-define=ALIAS_BASE_URL=https://clearcutradio.app
```

### Web Push Notifications

Use the browser's standard Web Push service for notifications. It does not need a Firebase account, a service-account key, or an Apple Developer account.

Supported browsers:

- Chrome, Chromium, and Edge on desktop and Android.
- Firefox on desktop and Android.
- Safari on macOS.
- Safari on iPhone and iPad 16.4 or later, after adding Clearcut to the Home Screen. A regular Safari tab cannot receive push.

The server generates a VAPID key pair on first start and stores it in `companion.json`. This key pair identifies the server to the push service. Set `VAPID_SUBJECT` to your contact address or site URL. Apple rejects `localhost` and `.local` subjects, so do not use them. Those values fall back to the project default with a warning.

How it works:

1. Sign in and open **Settings > Notifications**.
2. Select **Start on this Device** and allow notifications.
3. Add alert rules. Rules belong to the account and appear on every device.
4. Only one device is active at a time. Starting on another device switches delivery to it. Other devices remain listed and can be removed.

Use **Import Mobile Rules** to load an **Export Alert Rules** file from Clearcut Mobile. Rules are added after your current ones, or replace them; duplicate rules are skipped.

Alert rules can include an optional **From radios** filter with IDs or aliases. Keyword rules can use regular expressions. Manual aliases from the system's alias table resolve to IDs when the rule is saved. Live Clearcut stream events omit `sourceList`, so the notifier looks up source details through the calls API only for talkgroups watched by source-filtered rules. It then caches them for the transcript event. A call with multiple radios matches if any source matches.

Requirement: HTTPS, or localhost for testing. The browser's push service may be unreachable on a restricted network.

If iPhone or iPad says Web Push is not available:

1. Update to iOS or iPadOS 16.4 or later.
2. Open Clearcut in Safari and use **Share > Add to Home Screen**.
3. Open Clearcut from the new Home Screen icon, not from a Safari tab.
4. If the icon was added before this release, remove it and add it again. It then opens as a standalone web app instead of a bookmark.

Custom sounds, Android notification channels, and Do Not Disturb categories are not available through Web Push. The phone's notification settings control those.

### Run without Docker

Use Node 20 or newer to run the companion directly.

From this folder:

```bash
npm ci
node server.js
```

Open <http://localhost:8081>. Data is written to `data/companion.json`.

### Back up and restore

Back up the account data file. It includes favorites, rules, devices, and the VAPID keys. Losing the VAPID private key breaks existing push subscriptions. Replace `clearcut-companion` with your container name if different.

```bash
docker cp clearcut-companion:/data/companion.json ./companion-backup.json
```

Restore it. Replace the container name if yours differs.

```bash
docker stop clearcut-companion
docker cp ./companion-backup.json clearcut-companion:/data/companion.json
docker start clearcut-companion
```

## Reference

Use these reference sections for capabilities, settings, and limits.

### Capabilities

The companion provides these features.

- Browse systems and talkgroups, each showing its ID and when it was last heard. Talkgroups with no calls are hidden unless you search, and the **Only transcribed** filter is remembered.
- Click the pencil on a favorite to edit its custom name and talkgroup list; leave the name blank to show its talkgroup names again. Drag the handle to reorder favorites.
- Listen to live calls, search transcripts, play audio, request transcripts, copy call IDs, open a call in the timeline, or download audio, and correct transcripts.
- Save favorites in the browser or in an account. Sign in to the same account from Clearcut Mobile to sync favorites across devices, or import and export them between browsers and accounts. Open the **Account** dialog to copy favorites either way between the browser and account.
- Search historical calls by system, talkgroup, time range, and keyword. Click a result or use **Open in timeline** in its actions to open it in the stream highlighted; Back returns to the results.
- Set a start page, add hidden systems, and back up settings.
- Use Web Push notifications in **Settings > Notifications** with account-wide rules. One device receives at a time, and enabling on another device switches delivery. Rules can be limited to radio IDs or aliases, and keywords can use regular expressions.
- Manage system-level manual radio aliases at `/admin`; both web and mobile call cards show them before OTA aliases.

### Configure

Edit the environment values in your Compose file, then run `docker compose up -d`.

| Variable | Default | Purpose |
|---|---|---|
| `PORT` | `8081` | HTTP port |
| `HOST` | `0.0.0.0` | Listen address |
| `DATA_DIR` | `./data` or `/data` | Accounts, favorites, rules, and push data |
| `SESSION_DAYS` | `30` | Login lifetime |
| `ALLOW_REGISTRATION` | `1` | Set to `0` to close signups |
| `COOKIE_SECURE` | `auto` | `1` forces secure cookies; `0` never |
| `TRUST_PROXY` | `0` | Set to `1` behind nginx |
| `CORRECTIONS_URL` | relay corrections URL | Empty turns corrections off |
| `ADMIN_SOCKET` | `$DATA_DIR/admin.sock` | Admin CLI socket; `off` disables it |
| `ADMIN_PASSWORD` | empty | Password for `/admin`; empty hides the page and admin API |
| `VAPID_SUBJECT` | `mailto:clearcutfeedback@aidanlemay.com` | Web Push contact; use your address or site URL |

### Limits

The companion has these operational limits.

- On iOS, Web Push requires adding the site to the Home Screen. There is no push inside a normal Safari tab.
- One notification device per account is active at a time.
- Web Push cannot use per-rule custom sounds, Android channels, or Do Not Disturb overrides.
- There is no self-service password reset. An administrator resets passwords with `node admin.js passwd`.
- Transcript corrections are queued in the browser when the relay is unreachable, then retried later.
- Favorites saved while logged out stay in that browser's `localStorage`. When the browser already has different local favorites, signing out asks whether to keep the account favorites in the browser or return to those local favorites. An empty browser isn't treated as different; copy account favorites into it from the **Account** dialog before signing out if you want them kept there.

## Explanation

Use this section to understand the companion's security model and architecture.

### Security and architecture

The companion keeps accounts, favorites, rules, and push state in one JSON file and proxies Clearcut requests to avoid CORS.

- Passwords use scrypt. Session tokens are random, stored hashed, and sent in an HttpOnly `SameSite=Lax` cookie.
- Alias admin sessions are in memory and sent in an HttpOnly `SameSite=Strict` cookie. Login attempts are rate limited.
- State-changing requests check the `Origin` header.
- The server uses Node built-ins plus `web-push`. Accounts, sessions, favorites, notification rules, push subscriptions, and VAPID keys live in one JSON file.
- The server proxies Clearcut API and audio requests because `clearcutradio.app` does not send CORS headers.
- Push delivery goes only to the account's active device. Web Push is standards-based; the browser's push service handles the last hop.
- The admin socket is local to the container and mode `0600`. nginx does not proxy it.
- Keep `companion.json` private. It contains password hashes, sessions, push endpoints, alias tables, and the VAPID private key.
