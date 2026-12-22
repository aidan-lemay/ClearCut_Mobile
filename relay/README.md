# Clearcut Mobile relay

The relay sends push notifications to Clearcut Mobile. It keeps always-on connections to Clearcut's live stream and checks every call and transcript against each phone's alert rules.

The relay sends a push through Firebase Cloud Messaging for Android or directly through Apple Push Notification service (APNs) for iOS. Phones do not need their own connection, so notifications cost them almost no battery.

## Documentation map

Use this map to choose the section that matches your task.

| Reader intent | Section | Use it for |
|---|---|---|
| Learn by doing | [Tutorials](#tutorials) | Set up Firebase, APNs, the relay, keys, and a phone |
| Complete a task | [How-to guides](#how-to-guides) | Publish the relay, update it, run it without Docker, and troubleshoot |
| Look up a fact | [Reference](#reference) | Check correction limits, security rules, and the API |
| Understand the design | [Explanation](#explanation) | Learn how the relay works and matches rules |

## Tutorials

Follow these steps to configure and start the relay for the first time.

### What you need

Gather these prerequisites before you start.

- A Linux server with Docker and Docker Compose. These steps were written for Debian.
- A domain name or other address your users' phones can reach, ideally with HTTPS. See [Reaching the relay](#reaching-the-relay).
- The Firebase project that the Android app is built with. Push works only from the Firebase project whose config is in the app, so one Firebase project serves one build of the app.
- An Apple Developer Program account for iOS push notifications. Free accounts cannot provision the Push Notifications capability.

### 1. Set up Firebase

Do this once, in a browser.

1. In the [Firebase console](https://console.firebase.google.com), create a project. Google Analytics is not needed.
2. **Add an Android app** with the package name `com.aidanlemay.clearcut_mobile`.
3. Download `google-services.json` and put it at `android/app/google-services.json` in the app repository.
4. Skip the console's remaining SDK steps; the app is already set up for them.
5. Rebuild the app. Builds without this file work, but their notification settings say push is not available.
6. Open **Project settings > Service accounts** and select **Generate new private key**.
7. Save the downloaded file on the server as `relay/data/firebase-service-account.json`.
8. Under **Project settings > Cloud Messaging**, check that **Firebase Cloud Messaging API (V1)** is enabled. It is enabled by default on new projects.

`google-services.json` is kept out of git by `android/.gitignore`. The service account key is a secret: anyone with it can send notifications to every phone using the app. Keep it on the server only.

### 1a. Set up APNs for iOS

iOS does not use Firebase. The relay talks to APNs directly with a token auth key. Do this once.

1. In the [Apple Developer portal](https://developer.apple.com/account/resources/authkeys/list), create a key with **Apple Push Notifications service (APNs)** enabled.
2. Download the `.p8` file once and note its **Key ID** and your **Team ID**.
3. Save it on the server as `relay/data/apns-auth-key.p8`.
4. Add the APNs settings to the relay's Compose environment:

```yaml
environment:
  APNS_KEY_ID: ABC123DEFG
  APNS_TEAM_ID: TEAM123456
  APNS_TOPIC: com.aidanlemay.clearcutmobile
```

`APNS_TOPIC` is optional and defaults to `com.aidanlemay.clearcutmobile`. The topic MUST match the iOS app's bundle ID.

Debug iOS builds register with the APNs sandbox; release builds register with production. The relay records which one each phone used. APNs keys work for both.

### 2. Start the relay

Run these commands on the server.

1. Clone the repository:

   ```bash
   git clone https://github.com/aidan-lemay/ClearCut_Mobile.git
   ```

2. Change to the relay directory:

   ```bash
   cd ClearCut_Mobile/relay
   ```

3. Create the data directory:

   ```bash
   mkdir -p data
   ```

4. Copy the Firebase key into the data directory:

   ```bash
   cp /path/to/firebase-service-account.json data/
   ```

5. Start the relay:

   ```bash
   docker compose up -d --build
   ```

6. Watch the log:

   ```bash
   docker compose logs -f
   ```

The first build takes a few minutes and runs the relay's tests. The log should say what is configured, such as `Push senders: fcm+apns` or `Push senders: fcm`. A missing sender is only logged. The relay still runs, and the app warns that the relay cannot send notifications for that platform.

The relay listens on port 8080. To use another host port, change the left side of `"8080:8080"` in `docker-compose.yml`.

### 3. Make access keys

Make one key for each person.

1. Create the key:

   ```bash
   docker compose exec relay relay keys create alice
   ```

   The key is shown once, starting with `ccr_`. Send it to that person privately. The relay stores only a hash of it, so a lost key cannot be recovered. Revoke it and make another.

2. List keys and their phone counts:

   ```bash
   docker compose exec relay relay keys list
   ```

3. Revoke a person's key and stop their phones:

   ```bash
   docker compose exec relay relay keys revoke alice
   ```

4. List phones, their rules, and when each last got a push:

   ```bash
   docker compose exec relay relay devices
   ```

Changes to keys take effect in the running relay within 15 seconds. Times in this output are in UTC.

### 4. Connect a phone

In the app, open **Settings > Notifications** and enter these values.

- **Server address:** The relay's domain or IP address, such as `relay.example.com`. Addresses without `http://` use HTTPS.
- **Port:** Only needed if the relay is not on the standard port, which is 443 for HTTPS and 80 for `http://`.
- **Access key:** The `ccr_...` key.

Select **Connect**, send a test notification, and add alert rules.

## How-to guides

Use these guides to publish, update, run, and troubleshoot the relay.

### Reaching the relay

The relay serves plain HTTP only. Put HTTPS in front of it for phones away from home, so access keys are not sent in the clear. Phones then use the relay's domain with no port.

On your home network, you MAY skip HTTPS and enter `http://<server-ip>` with port `8080`. The app warns that the key is sent unencrypted.

#### Cloudflare Tunnel

A tunnel gives the relay an HTTPS address without opening ports. You need a domain whose DNS is on Cloudflare.

1. In the Cloudflare dashboard, open **Zero Trust > Networks > Tunnels** and create a **Cloudflared** tunnel.
2. From its install instructions, copy the token after `--token`. You do not need to run the commands.
3. Add a **public hostname** to the tunnel, such as `relay.example.com`, with service type **HTTP** and URL `relay:8080`.
4. In the `relay` folder on the server, create `.env`:

   ```ini
   TUNNEL_TOKEN=eyJ...
   ```

5. Create `docker-compose.override.yml`. Docker Compose merges it with `docker-compose.yml` automatically:

   ```yaml
   services:
     cloudflared:
       image: cloudflare/cloudflared:2026.10.3
       container_name: clearcut-relay-tunnel
       restart: unless-stopped
       command: tunnel --no-autoupdate run
       environment:
         TUNNEL_TOKEN: ${TUNNEL_TOKEN}
       depends_on:
         - relay
   ```

6. Restrict the token file:

   ```bash
   chmod 600 .env
   ```

7. Start the tunnel:

   ```bash
   docker compose up -d
   ```

8. Check the tunnel log:

   ```bash
   docker compose logs cloudflared
   ```

   The log should show `Registered tunnel connection`.

The token lets anyone run your tunnel, so keep `.env` on the server. Both files are untracked, so `git pull` leaves them alone.

Two Cloudflare features can block the app:

- **Bot Fight Mode** (Security > Bots) may answer the app with a challenge page meant for browsers. The app then says the address does not look like a Clearcut relay. Turn it off for the relay's hostname, for example with a WAF rule that skips bot protection there.
- **Cloudflare Access** login pages cannot be used by the app. Do not put Access in front of the relay; its access keys already protect it.

#### nginx

Serve the relay behind nginx. nginx can itself sit behind a Cloudflare Tunnel.

```nginx
server {
    listen 80;
    server_name relay.example.com;

    # The relay refuses request bodies over 512 KB anyway.
    client_max_body_size 1m;

    location / {
        # nginx in Docker, on the same network as the relay. Looking the
        # relay up through Docker's DNS on each request means a rebuilt relay,
        # which gets a new address, is found without reloading nginx.
        resolver 127.0.0.11 valid=10s;
        set $relay http://clearcut-relay:8080;
        proxy_pass $relay;
        # nginx installed on the host instead:
        # proxy_pass http://127.0.0.1:8080;

        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

Add a `listen 443 ssl` block with your certificate if nginx terminates HTTPS itself. nginx passes the `Authorization` header through by default. Do not strip it, since it carries the access key.

#### Caddy

Point a domain at your home's IP address, forward ports 80 and 443 to the server, and use this Caddyfile. Caddy gets a certificate automatically.

```caddyfile
relay.example.com {
    reverse_proxy localhost:8080
}
```

#### Running the relay in an existing Compose file

To run the relay alongside other services, add this service to your Compose file. Adjust the paths to where the repository is cloned.

```yaml
  clearcut-relay:
    build:
      context: /root/ClearCut_Mobile      # the repository root, not relay/
      dockerfile: relay/Dockerfile
    image: clearcut-relay
    container_name: clearcut-relay
    restart: unless-stopped
    volumes:
      - /root/ClearCut_Mobile/relay/data:/data
    # Reachable only from containers on the same network, such as nginx or
    # cloudflared. If nginx runs on the host, use this instead of "expose":
    #   ports:
    #     - "127.0.0.1:8080:8080"
    expose:
      - "8080"
```

The build context MUST be the repository root, because the image also includes `packages/clearcut_core`. Stop the relay's own Compose setup first with `docker compose down` in `relay/`, so two relays do not share the data folder. Update with `git pull`, then run `docker compose up -d --build clearcut-relay`.

### Updating and backups

Update the relay and back up its data folder.

1. Pull the new code:

   ```bash
   git pull
   ```

2. Rebuild and restart the relay:

   ```bash
   docker compose up -d --build
   ```

Everything the relay keeps is in `relay/data`: `keys.json`, `devices.json`, `corrections.jsonl`, `bans.json`, the Firebase key, and the APNs key. Back up that folder to keep keys and registered phones. If `devices.json` is lost, phones re-register the next time their notification settings change or the app restarts.

### Troubleshooting

Start with `docker compose logs relay`, then match the symptom in this table.

| What you see | What it means |
|---|---|
| `pushes are only logged, not sent` | `data/firebase-service-account.json` is missing. Add it and run `docker compose restart`. |
| `Push failed with 403` or `401` | The Firebase key is from a different project than the app's `google-services.json`, or the Cloud Messaging API is turned off. |
| `Removing device ...: its push token is no longer valid` | That phone uninstalled the app or reset its push registration. It re-registers when the app next opens. |
| `APNs push failed: 403` | The APNs key ID or team ID is wrong, the key was revoked, or the topic does not match the app bundle ID. |
| iOS says the relay has no APNs key | `apns-auth-key.p8`, `APNS_KEY_ID`, or `APNS_TEAM_ID` is missing. Add them and restart. |
| `SSE error: ... Connection closed` every couple of minutes | Normal. Clearcut drops quiet streams, and the relay reconnects. |
| The app says the key was not accepted | The key was revoked or mistyped. `relay keys list` shows the keys that exist. |
| The app says the address does not look like a relay | Something else answered: check the proxy or tunnel settings and Cloudflare's bot protection. `curl https://relay.example.com/healthz` should print `{"ok":true}`. |
| `This access key already has 10 phones registered` | That person has too many phones registered. Phones are removed when they unsubscribe or uninstall the app; raise `RELAY_MAX_DEVICES_PER_KEY` if needed. |

### Running without Docker

Use the [Dart SDK](https://dart.dev/get-dart) to run the relay without Docker.

1. Change to the relay directory:

   ```bash
   cd relay
   ```

2. Install the Dart packages:

   ```bash
   dart pub get
   ```

3. Run the tests:

   ```bash
   dart test
   ```

4. Start the relay:

   ```bash
   RELAY_DATA_DIR=data dart run bin/relay.dart serve
   ```

Settings come from environment variables:

| Variable | Default | Purpose |
|---|---|---|
| `RELAY_PORT` | `8080` | Port to listen on |
| `RELAY_DATA_DIR` | `data` (`/data` in Docker) | Where keys, phones, and push credentials are kept |
| `FCM_CREDENTIALS` | `$RELAY_DATA_DIR/firebase-service-account.json` | The Firebase service account key |
| `APNS_KEY_PATH` | `$RELAY_DATA_DIR/apns-auth-key.p8` | The APNs token auth key |
| `APNS_KEY_ID` | none | The APNs key ID |
| `APNS_TEAM_ID` | none | Your Apple Developer team ID |
| `APNS_TOPIC` | `com.aidanlemay.clearcutmobile` | The iOS app bundle ID |
| `RELAY_MAX_DEVICES_PER_KEY` | `10` | How many phones one access key can register |

## Reference

Use these reference sections for correction limits, security rules, and the relay API.

### Transcript corrections

When someone corrects a call's transcript in the app, the app sends it to `POST /v1/corrections` for retraining transcription later. Unlike everything else on the relay, this endpoint needs no access key: anyone with the app can send corrections. The relay writes them to `data/corrections.jsonl`.

#### The file

The relay writes [JSON Lines](https://jsonlines.org): one JSON object per line, oldest first, with every field on every line. Each line is one correction:

```json
{"id":"q3V9x0aB4kL2mN8p","receivedAt":"2026-11-23T18:04:11.402Z","installId":"iX2c...","ip":"203.0.113.5","appVersion":null,"callId":"6740f1...","systemId":"us-ny-monroe","talkgroupId":1001,"audioFile":"audio/us-ny-monroe/1001/1700000000-1.m4a","audioUrl":"https://audio.clearcutradio.app/us-ny-monroe/1001/1700000000-1.m4a","originalTranscript":"engine for to scene","correctedTranscript":"engine four to scene","submittedAt":"2026-11-23T18:04:09.118Z"}
```

| Field | Meaning |
|---|---|
| `id` | Made by the relay, unique to this line. |
| `receivedAt` | When the relay got it, UTC. |
| `installId` | A random ID the app makes when it is installed. It identifies one install of the app, not a person or phone, and is not linked to access keys. |
| `ip` | The address it was sent from, as the relay limits and bans it: IPv4 as is, IPv6 as its /64, such as `2001:db8:1:2::/64`. Behind a proxy, this is only the real sender's address if `RELAY_CLIENT_IP_HEADER` is set. |
| `appVersion` | Reserved for the app's version; currently always `null`. |
| `callId`, `systemId`, `talkgroupId` | The call, as Clearcut identifies it. |
| `audioFile`, `audioUrl` | The call's audio, as Clearcut's path and as a full URL. May be `null`. |
| `originalTranscript` | Clearcut's transcript when the correction was made. Empty if there was not one. |
| `correctedTranscript` | The person's correction. |
| `submittedAt` | When the person made the correction, by the phone's clock. Sent later if the phone was offline. |

If the same install corrects a call twice, the relay keeps both lines; use the later one. To read the file in Python:

```python
import json
with open("corrections.jsonl") as f:
    corrections = [json.loads(line) for line in f]
```

To hand over a batch, copy the file and then empty it, so the next batch starts fresh:

```bash
cp data/corrections.jsonl corrections-$(date +%F).jsonl && : > data/corrections.jsonl
```

#### Limits and filtering

Because this endpoint is public, it assumes a sender may be a bot.

- **Rate limits:** Each IP address can send 30 corrections an hour. Each install can send 200 a day. Everyone together can send 5,000 a day. IPv6 addresses are limited by their /64 network, so one phone cannot dodge the limit by changing address. Requests over a limit get `429`, or `503` for the daily total, with `Retry-After`. Malformed requests count against the IP limit too, so a flood of junk is limited the same way. The app keeps corrections that were turned away and sends them later.
- **Filtering:** Requests MUST be JSON and under 16 KB. Every field is checked. IDs must look like Clearcut IDs, transcripts must be under 4,000 characters, and a correction must differ from the original. Control characters and web links are refused.
- **Disk:** Once `corrections.jsonl` reaches 200 MB, the relay refuses new corrections until you empty it.
- **Browsers:** The relay sends no CORS headers and requires a JSON content type, so a web page cannot make its visitors' browsers send corrections.
- **Logs:** The relay logs refusals once per sender per hour, so a flood cannot fill the relay's logs either.

#### Strikes and bans

You or the relay can ban senders by install ID or IP address. **Banned senders are not told:** their corrections get the usual success reply but are not logged. A bot then keeps using an ID you already ignore instead of making a new one.

**Automatic bans.** Each refused request is a strike against the sender's IP address. It is also a strike against the install ID if the request had one. A request is refused for invalid data, a link, being too large or not JSON, or going over a rate limit. 10 strikes in a day (`RELAY_CORRECTIONS_STRIKES`) ban the sender:

| Automatic ban | Install ID | IP address |
|---|---|---|
| First | 1 day | 1 day |
| Second | 7 days | 7 days |
| Third and later | For good | 7 days |

The relay never bans IP addresses for good automatically, because a phone carrier can put many people behind one address. The app never sends invalid corrections, so real users are very unlikely to collect strikes. Each automatic ban is logged, like `Banned install iH7dK2pQ… for 1 day after 10 refused requests (last: Corrections can't contain links.)`.

**Banning by hand:**

1. List installs by correction count:

   ```bash
   docker compose exec relay relay corrections senders
   ```

2. Ban an install ID with a reason and purge its corrections:

   ```bash
   docker compose exec relay relay corrections ban <install ID> --reason "spam" --purge
   ```

3. Ban an IP address for 7 days:

   ```bash
   docker compose exec relay relay corrections ban 203.0.113.5 --days 7
   ```

4. List every automatic and manual ban:

   ```bash
   docker compose exec relay relay corrections bans
   ```

5. Unban an install ID or IP address:

   ```bash
   docker compose exec relay relay corrections unban <install ID or IP>
   ```

- `--purge` also deletes the corrections that install or IP address already sent.
- `--days` ends the ban after that many days; without it, the ban lasts for good.
- IPv6 addresses are banned by their /64, as they are limited.
- Bans apply to the running relay at once and are kept in `data/bans.json`.
- `unban` also forgets the sender's history, so a later automatic ban starts at 1 day again.

`senders` shows the IP address each install last sent from. Requests that were refused are not in `corrections.jsonl`, so for those, look in `docker compose logs relay` for lines like `Corrections rate limited for IP 203.0.113.5`.

#### Settings

Change the limits with these environment variables in `docker-compose.yml` under `environment:`.

| Variable | Default |
|---|---|
| `RELAY_CORRECTIONS_PER_IP_PER_HOUR` | `30` |
| `RELAY_CORRECTIONS_PER_INSTALL_PER_DAY` | `200` |
| `RELAY_CORRECTIONS_PER_DAY` | `5000` |
| `RELAY_CORRECTIONS_MAX_MB` | `200` |
| `RELAY_CORRECTIONS_STRIKES` | `10` refused requests a day before an automatic ban |
| `RELAY_CORRECTIONS` | Set to `off` to turn corrections off. |

Rate limits and strike counts are kept in memory, so restarting the relay resets them. Bans are kept on disk and are not reset.

#### Behind a proxy or tunnel: set `RELAY_CLIENT_IP_HEADER`

Behind Cloudflare, nginx, or Caddy, every request reaches the relay from the proxy's address. Without this setting, **everyone shares one IP limit**. Tell the relay which header holds the sender's real address:

| In front of the relay | Set `RELAY_CLIENT_IP_HEADER` to |
|---|---|
| Cloudflare Tunnel | `CF-Connecting-IP` |
| nginx, with the config above | `X-Real-IP` |
| Caddy | `X-Forwarded-For` |

```yaml
services:
  relay:
    environment:
      RELAY_CLIENT_IP_HEADER: CF-Connecting-IP
```

Set this only when the relay cannot be reached except through that proxy. Anyone can send these headers, so if the relay's port is also open directly, a bot could make up an address for every request. With the Compose setups above, keep the port on `127.0.0.1` or use `expose` instead of `ports`. When the header is not set, the relay says so in its log at startup.

#### Extra protection with Cloudflare

If the relay is behind Cloudflare, a rate limiting rule there stops floods before they reach your server. Under **Security > WAF > Rate limiting rules**, add a rule matching **URI Path equals `/v1/corrections`**, counting by IP. For example, use 20 requests per minute with action **Block**. The free plan includes one such rule.

### Security

The relay limits access, protects keys, and isolates its container by design.

- **Access keys** are 256-bit random values. The relay stores only their SHA-256 hashes, so `keys.json` does not give anyone access. Each phone stays tied to the key it registered with, so one person cannot change or remove another person's phone.
- **Limits:** A key can register up to 10 phones (`RELAY_MAX_DEVICES_PER_KEY`), each with up to 50 rules covering up to 10 systems. Requests over 512 KB are refused. These limits stop a leaked key from making the relay open unlimited Clearcut connections. If a key leaks, revoke it.
- **Transcript corrections** are the one thing that needs no key. See [Limits and filtering](#limits-and-filtering) and [Strikes and bans](#strikes-and-bans) for how they are protected, and set `RELAY_CLIENT_IP_HEADER` behind a proxy.
- **The Firebase service account key and APNs key** can send notifications to your users. Keep them only in `relay/data`, and restrict the folder with `chmod 700 relay/data`.
- **HTTPS:** The relay serves plain HTTP, so put HTTPS in front of it for anything beyond your home network. See [Reaching the relay](#reaching-the-relay).
- **Logs** include phone IDs, key names, and the start of push tokens, but never access keys.
- **The container** has no shell or other programs, only the relay itself.

### API

Phones use this API; it is listed for troubleshooting. Every request except `/healthz` needs an `Authorization: Bearer <key>` header.

| Request | Purpose |
|---|---|
| `GET /healthz` | Returns `{"ok": true}` if the relay is running |
| `GET /v1/status` | Checks a key. Returns the key's name and configured senders, such as `"push": "fcm+apns"` |
| `PUT /v1/devices/<id>` | Registers or updates a phone: its push token, platform (`android` or `ios`), APNs environment, rules, and pause |
| `DELETE /v1/devices/<id>` | Unsubscribes a phone |
| `POST /v1/devices/<id>/test` | Sends the phone a test notification |

A phone is tied to the key it registered with, so one person's key cannot change another person's phone.

## Explanation

Use these sections to understand how the relay works and matches rules.

### How the relay works

The relay sits between Clearcut and each push service.

```text
Clearcut stream ──▶ relay (rules, matching) ──┬──▶ Firebase ──▶ Android
                                             └──▶ APNs ──────▶ iOS
```

Phones connect with an access key that you make for each person. The app's alert rules, pause and unsubscribe controls all talk to the relay.

### How rules are matched

The relay matches calls and transcripts against each phone's rules as they arrive.

- **Every call:** A notification for each call, updated with its transcript if one arrives. The update replaces the first notification without making a second sound.
- **Every transcript:** A notification once each call is transcribed.
- **Transcripts with keywords:** Only transcripts containing a keyword. Keywords match whole words and ignore case, so `fire` matches "Fire!" but not "firearm". End a keyword with `*` to match the start of words, like `fire*`. Phrases like `shots fired` work too. With **Use regular expressions** turned on, each keyword is a case-insensitive regex matched anywhere in the transcript.
- **From radios (optional):** Any rule can be limited to calls whose `sourceList` includes a radio ID or alias. Live upload and transcript events do not include sources. When a source-filtered rule watches a talkgroup, the relay looks up the call through Clearcut's calls API and caches its sources for the transcript. A call with multiple radios matches if any radio matches. The app resolves manual aliases to IDs before sending the rule; unknown alias text matches the call's OTA alias.

Each push includes the IDs of the rules it matched. The app uses them to show the push in the notification category of the most urgent rule the user set.

Transcripts exist only for talkgroups that Clearcut transcribes, so the transcript modes never fire for other talkgroups. The app warns about this when making a rule.

The relay opens one Clearcut connection per system, covering the talkgroups that active rules need. It reconnects whenever Clearcut drops the stream, which Clearcut does after about two minutes without calls. The relay does not watch phones that are paused or rules that are switched off.
