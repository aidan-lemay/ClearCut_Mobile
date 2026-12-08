# Clearcut Web

**BLUF:** This is a self-hosted web companion for Clearcut Mobile. Run it in
Docker Compose behind nginx. It has no build step and no npm dependencies.

## Capabilities

- Browse systems and talkgroups. See when each talkgroup was last heard.
- Listen to live calls, search transcripts, play audio, request transcripts,
  copy or download audio, and correct transcripts.
- Save favorites in the browser or in an account. Import and export them
  between browsers, accounts, and Clearcut Mobile.
- Search historical calls by system, talkgroup, time range, and keyword.
- Set a start page, add hidden systems, and back up settings.
- Push notifications are not included.

## Deploy with Docker Compose

Requirements: Docker and Docker Compose. Add nginx for a domain name or HTTPS.

From this folder:

```sh
docker compose up -d --build
docker compose logs -f
```

The app listens on `127.0.0.1:8081`. Confirm it is running:

```sh
curl http://127.0.0.1:8081/healthz
```

Expected: `{"ok":true,"version":"..."}`. Data is kept in the
`companion-data` volume at `/data/companion.json`.

## Add to an existing Compose file

Add this service to your existing Compose file. Set `build.context` to the
`companion` folder, relative to that Compose file or as an absolute path.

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

volumes:
  clearcut-web-data:
```

Deploy the service:

```sh
docker compose up -d --build clearcut-web
docker compose logs -f clearcut-web
```

Use `expose` when nginx runs in the same Compose file or on the same Docker
network. If nginx runs on the host, replace `expose` with:

```yaml
    ports:
      - "127.0.0.1:8081:8081"
```

If nginx belongs to a different Compose project, attach both services to a
shared external network. If the Compose file is outside this repository, use
the full path to `ClearCut_Mobile/companion` for `build.context`.

## Serve through nginx

Copy `nginx.conf.example` into your nginx configuration. The proxy must forward
these headers, and it must not buffer the live stream.

### nginx on the Docker host

Use the host port mapping shown above, then:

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

### nginx in Docker

Put nginx and `clearcut-web` on the same Docker network and use the service
name. Docker DNS is resolved on each request, so nginx finds a rebuilt
container:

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

`proxy_buffering off` keeps call audio events from arriving late. Set
`TRUST_PROXY=1` so login limits and cookie security see the real client.

### HTTPS

Terminate TLS in nginx. Add `listen 443 ssl` and your certificate settings,
then set `COOKIE_SECURE=1` in the Compose environment. Alternatively, keep
`COOKIE_SECURE=auto` and make sure nginx sends `X-Forwarded-Proto`.

## Configure

Edit the environment values in your Compose file, then run
`docker compose up -d`.

| Variable | Default | Purpose |
| --- | --- | --- |
| `PORT` | `8081` | HTTP port |
| `HOST` | `0.0.0.0` | Listen address |
| `DATA_DIR` | `./data` or `/data` | Account and favorites storage |
| `SESSION_DAYS` | `30` | Login lifetime |
| `ALLOW_REGISTRATION` | `1` | Set to `0` to close signups |
| `COOKIE_SECURE` | `auto` | `1` forces secure cookies; `0` never |
| `TRUST_PROXY` | `0` | Set to `1` behind nginx |
| `CORRECTIONS_URL` | relay corrections URL | Empty turns corrections off |
| `ADMIN_SOCKET` | `$DATA_DIR/admin.sock` | Admin CLI socket; `off` disables it |

## Manage accounts

The admin CLI talks to a local Unix socket. The companion must be running.
The socket is not reachable over the network.

| Command | Action |
| --- | --- |
| `node admin.js list` | List users, creation dates, favorites, and sessions |
| `node admin.js search <text>` | Search usernames and IDs |
| `node admin.js passwd <username\|id>` | Set a password and sign out all sessions |
| `node admin.js delete <username\|id>` | Delete the user, favorites, and sessions |

Delete asks for confirmation. Add `--yes` to skip it. Passwords use a hidden
prompt; `--password-stdin` reads one from stdin for scripts.

Run the commands from this folder:

```sh
node admin.js list
node admin.js search aidan
node admin.js passwd aidan
node admin.js delete aidan
```

In Docker, replace `clearcut-companion` if your container has another name:

```sh
docker exec -it clearcut-companion node admin.js list
docker exec -it clearcut-companion node admin.js passwd aidan
```

The admin socket is created at `/data/admin.sock` with mode `0600`. Set
`ADMIN_SOCKET=off` to disable it. A password reset signs the user out
everywhere.

## Run without Docker

Use Node 20 or newer. From this folder:

```sh
node server.js
```

Open <http://localhost:8081>. Data is written to `data/companion.json`.

## Back up and restore

Back up the account and favorites file. Replace `clearcut-companion` with your
container name if different.

```sh
docker cp clearcut-companion:/data/companion.json ./companion-backup.json
```

Restore it. Replace the container name if yours differs.

```sh
docker stop clearcut-companion
docker cp ./companion-backup.json clearcut-companion:/data/companion.json
docker start clearcut-companion
```

## Security and architecture

- Passwords use scrypt. Session tokens are random, stored hashed, and sent in
  an HttpOnly `SameSite=Lax` cookie.
- State-changing requests check the `Origin` header.
- The server uses only Node built-ins. Accounts, sessions, and favorites live
  in one JSON file.
- The server proxies Clearcut API and audio requests because
  `clearcutradio.app` does not send CORS headers.
- The admin socket is local to the container and mode `0600`. It is not
  proxied by nginx.
- Keep `companion.json` private. It contains password hashes and sessions.

## Limits

- No push notifications. Use the mobile app for those.
- There is no self-service password reset. An administrator resets passwords
  with `node admin.js passwd`.
- Transcript corrections are queued in the browser when the relay is
  unreachable, then retried later.
- Favorites saved while logged out stay in that browser's `localStorage`.
  Export them or copy them into an account before changing browsers.
