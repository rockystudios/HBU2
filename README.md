# Note: This website will ALWAYS continue even though some dumb ah hackers who know don't what they are doing tried to hack us XD!

# HBU2
The HBU home page requires users to log in or create an account before using the desktop. New users need an invitation code from an HBU member, and account creation remains restricted to the Arlington area. Saved sessions are verified again on entry. This is a front-end access gate, not protection for directly accessible static files; account data and actions still rely on server-side authentication.

New-account announcements appear in every conversation. Role changes are announced in the main or school chat open when the role is assigned; switch to one of those chats before changing roles. Mutes are announced in the chat where they happen. Re-created accounts are not announced as new accounts.

## Combined Supabase SQL

`supabase/all.sql` contains the combined migrations for HBU2. It is one idempotent transaction for an existing database. Take a recent backup first: it replaces functions and changes data, triggers, policies, and privileges. It requires the existing `public.accounts` and `public.messages` tables, Supabase roles, and an already enabled gateway lockdown with a configured token hash, which it preserves.

Copy `supabase/all.sql` into the Supabase SQL Editor and run it after review. It does not deploy Edge Functions or configure their secrets. All future database changes are appended to this same file as a new `-- ========== name ==========` section before the final `commit;`, and you re-run the whole file.

### Existing account recreation

Running `supabase/all.sql` marks existing accounts for one-time re-creation using the same username and password plus an unused invitation code. It preserves each account row and its existing data; Rocky is exempt, and accounts created afterward are unaffected. Re-running the bundle does not re-mark accounts. Deploy the updated `supabase/functions/send-message` Edge Function and publish the updated site as well. Re-creation remains subject to the Arlington signup-area check.

In Owner > People, Rocky can give an existing account 1–20 extra invitation codes at a time. The codes appear for copying so Rocky can privately share one with someone who has not re-created their account yet; remaining codes appear in that account's Invitations app, subject to the existing Arlington location check. Run `supabase/all.sql` and deploy the updated `send-message` Edge Function to enable this feature.

## Proxy browser

The **Proxy** app connects to a separately hosted browsing proxy; GitHub Pages cannot run the server. Enter the server's HTTPS origin in the app and press Connect. The address is saved on the current device. Closing the app unloads the proxy frame. Browsing traffic, including any credentials entered into websites, passes through the proxy operator; only use a server you trust. Some sites may not work, and browsers that block third-party storage or service workers may require opening the proxy server directly instead of embedding it.

The Node server is in `proxy/`. For a local trial, install Node.js 22 or newer and run `cd proxy && npm ci && npm start`, then visit `http://localhost:3030/`. It needs internet access to npm at startup and to the sites being browsed. Scramjet's bootstrap downloads its client components at startup, so those components can update independently of the lockfile. Local-only HTTP is supported for testing; use a separate HTTPS origin for production.

**Do not expose the server directly to the internet.** It listens only on `127.0.0.1` and has no built-in authentication or per-user isolation. For remote use, put it behind an HTTPS reverse proxy or private VPN that authenticates and authorizes every HTTP request **and WebSocket upgrade**, applies rate and connection limits, and forwards `/wisp/` WebSocket upgrades. Set `PROXY_ORIGIN=https://your-proxy-host` to the exact public origin, and `PORT` if needed. Permit HBU2 to embed the proxy in your reverse proxy's frame policy; authentication and third-party cookie restrictions may prevent embedding. Use a dedicated origin, never the HBU2 or another trusted app's origin. Multiple users may share proxy-origin browser storage; do not use it for sensitive accounts.

The proxy can initiate arbitrary network connections. Even with the library's private-address filtering, deploy it in an isolated environment with network egress rules blocking loopback, private, link-local, metadata and internal networks (IPv4 and IPv6), and restrict outbound ports. Do not rely on URL validation, origin checks, or DNS filtering alone for SSRF protection. Do not put database credentials or other secrets on the proxy host. No hosting or access control is provisioned by this repository.

The proxy uses [Scramjet and proxy-bootstrap](https://github.com/MercuryWorkshop/scramjet) and [wisp-js](https://github.com/MercuryWorkshop/wisp-js), licensed under AGPL-3.0. Operators must meet the applicable license obligations, including providing corresponding source to network users; retain and provide the exact versions and any modifications used in their deployment. See upstream repositories and installed package licenses for details.

### Example: private HTTPS deployment with nginx

This example needs a server you control, a dedicated hostname with a TLS certificate, nginx, and `htpasswd`. First isolate the Node process and enforce the egress restrictions above; ensure the ingress proxy can still reach its loopback listener. Install the Node dependencies with `npm ci` in `proxy/`, then run `PROXY_ORIGIN=https://proxy.example.com PORT=3030 npm start` under a process manager. Replace `proxy.example.com` everywhere below. Create `/etc/nginx/hbu-proxy.htpasswd` with `sudo htpasswd -c /etc/nginx/hbu-proxy.htpasswd your-username` and keep that file outside the repository. Never place passwords in HBU2 or this configuration.

Put these limits in nginx's `http` block:

```nginx
limit_req_zone $binary_remote_addr zone=hbu_proxy_requests:10m rate=20r/s;
limit_conn_zone $binary_remote_addr zone=hbu_proxy_connections:10m;
```

Add a TLS server block with your actual certificate paths:

```nginx
server {
    listen 443 ssl;
    server_name proxy.example.com;
    ssl_certificate /etc/letsencrypt/live/proxy.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/proxy.example.com/privkey.pem;

    auth_basic "Private HBU proxy";
    auth_basic_user_file /etc/nginx/hbu-proxy.htpasswd;
    limit_req zone=hbu_proxy_requests burst=60;
    limit_conn hbu_proxy_connections 30;
    add_header Content-Security-Policy "frame-ancestors 'self' https://rockystudios.github.io" always;

    location / {
        proxy_pass http://127.0.0.1:3030;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_read_timeout 3600s;
    }
}
```

Validate with `sudo nginx -t` before reloading nginx. Visit `https://proxy.example.com/` directly and sign in first, then enter that origin in HBU2's Proxy app. Test authentication on both ordinary requests and `/wisp/`, and check that unauthorized clients cannot reach the Node listener or bypass nginx. Depending on browser third-party authentication rules, the embedded app may still need the standalone proxy page. This example does not provision the host, TLS certificate, process manager, firewall, or egress isolation.

## HBU Survival App

HBU Survival is a standalone HbuOS app on the home screen under the **Survival** category. It is not listed in the Arcade game library. Open the **HBU Survival** app icon to launch the 3D Greenwild survival world inside its own HbuOS app window.

The app uses the same HBU2 sign-in as the rest of the site; there is no separate game account. Signed-in players join the shared Greenwild world, see other active survivors as 3D characters, and save their character position, health, hunger, thirst, inventory, crafted items, and shared world changes to Supabase. The app also keeps a browser-local save for recovery and offline play. Guests can play locally, but guest sessions are not visible to other players.

### Enable multiplayer and cloud saves on an existing HBU2 deployment

1. Run `supabase/all.sql` once in the Supabase SQL Editor. The app authenticates through the existing `public.hbu_login(text,text)` function.
2. Ensure the Supabase-hosted `hbu-gateway` Edge Function is deployed and configured with the gateway token.
3. Open HBU2, choose the **Survival** category on the home screen, open **HBU Survival**, and press **Play**. The connection pill should show **Multiplayer** when the database and gateway are ready.

Player positions and cloud saves sync through the Supabase-hosted HBU2 gateway every 2.5 seconds. The shared world stores collected-resource IDs, campfires, walls, and world time/day. Players are considered offline after 20 seconds without a sync. Closing the app saves locally and sends a best-effort leave update; the server's presence timeout handles unexpected disconnects. No WebSocket or new browser secret is required. The app uses the public Supabase publishable key already present in HBU2's frontend. Account passwords are sent only to the existing gateway-backed account-checking RPC over HTTPS and are not written to the game's local save.

This is a multiplayer prototype, not a cheat-proof competitive game: a modified client can still alter its own inventory or character stats. Server-side code authenticates the HBU2 account, bounds stored values, merges shared-world changes, and prevents direct table access by browser roles, but it does not validate every gameplay action as an authoritative game server would.

## Advertising

HBU uses a first-party advertiser-request system and does not load external ad-network scripts. The home-screen banner displays a "Your ad here" invitation linking to `advertise.html`. Advertisers can submit a contact name, contact details, an image, a secure HTTPS destination link, and a requested duration of 1–30 days.

Submissions are private and remain pending until Rocky reviews them in the Owner app. Approving a request publishes it in the home-screen banner immediately and starts its requested duration; approving a new request replaces the previous live ad. Expired or replaced ads and their stored images are permanently deleted by a Supabase Cron job every minute. Pending and rejected requests are not deleted by this job. HBU does not collect payments through the website; the confirmation tells advertisers Rocky will contact them about payment shortly.

Back up the database, then run `supabase/all.sql` in the Supabase SQL editor. It enables `pg_cron`, schedules cleanup, and immediately deletes existing expired and replaced ads. The form accepts PNG, JPEG, WEBP, or GIF images without a fixed original file-size limit, but the browser must be able to decode them. Large images are resized and compressed before submission; large animated GIFs become still images. The request table itself is not readable by browser users; only the Owner app's authenticated owner actions can review submissions. The approved-ad RPC exposes only the current approved ad.

Student ID is completely optional when creating an account. Run `supabase/all.sql` once in the Supabase SQL editor to update the signup function in an existing project.

## Dev role

The Dev role has a `</>` chat badge and no staff access or extra commands by default. For an existing role-editor setup, run `supabase/all.sql` in the Supabase SQL editor; new setups get it from `supabase/all.sql`. An existing Dev role is not overwritten. The owner can assign the role from the moderation panel and edit its permissions in the Owner app.

## Chat tips

The **Notifications** app and bell button keep up to 100 recent non-error alerts in this browser, separately for each signed-in account. Opening the app marks them read; **Clear all** removes them. DMs, mentions, group messages, wheel reminders and other non-error toasts can appear there while HBU is open. Browser notification permission is separate. History is local, not synchronized, and inbox checks are periodic and limited; messages received while HBU is closed may not all create alerts.

To announce new accounts, back up the database and run `supabase/signup-announcements.sql` in the Supabase SQL editor (or apply the updated `supabase/all.sql`). New signups then create a main-chat message from mod-bot and a private mod-bot DM to Rocky; no existing accounts are announced retroactively. Rocky's Notifications app picks up recent signup DMs when he signs in, with a browser-local seen list. The announcements and account insert occur in the same transaction, so an announcement insertion failure prevents that signup rather than leaving it half-created.

The owner can use `/device @user1 @user2` in main chat to privately check whether the accounts share a registered device ID. Device IDs identify browser storage, not a physical device or person, and can be reset or changed. If either account has no registered device IDs, the result is unavailable.

Ask `@mod-bot` in main chat for help with HBU apps, accounts, games, rewards, settings and privacy. The bot uses a brief feature guide rather than live account or server information, so it may not know newly added features or an answer; most users can ask once every five minutes.

Mod-bot shows a rotating tip in the main chat after one minute with chat open, then every five minutes of main-chat viewing. Tips are local to the current session, are visible only to you, and are not posted to the database or shown in DMs.

Direct messages are ordered by the latest sent or received message, with an unread dot for conversations containing a new incoming message. The dot clears after that conversation is loaded while Chat is visible. Read state is saved per account in this browser, not synchronized between devices. The inbox summary is used when available; otherwise the site checks individual conversations less frequently.

Game Hub shows artwork without cropping or enlarging it beyond its original dimensions. To provide a sharper image for a local game, add a high-resolution `cover.png`, `cover.webp` or another supported `cover` image in its game folder, or set `cover` in `game.json`. Existing third-party artwork is limited by the source image's resolution.

The emoji picker includes [Twemoji](https://github.com/twitter/twemoji) graphics by Twitter, Inc. and other contributors, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), and animated Otto robot GIFs by 小鹏 from [otto-emoji-gif-component](https://github.com/txp666/otto-emoji-gif-component), licensed under the MIT license included in `assets/emoji/otto/LICENSE`.

## Group chats

Use **New group** in Chat, enter a name and members like `@sigma, @rocky, @fdij`, and everyone is added (up to 5 people including you). Group chats need no Supabase changes: each message is sent as a normal DM to every member with a hidden group header, so nobody outside the group sees it. Everyone can create 3 groups per month (counted in the browser and rediscovered from your DMs). Only the creator can add or remove people. Sending takes about 2 seconds per member because of the DM cooldown.

Use **Leave group** to leave; the creator can add you back. The creator instead has **Close group**, which closes it for everyone. Delivery warnings name recipients whose messages could not be confirmed; check with them before retrying so others do not get duplicates. Group membership and leaving are implemented by cooperating clients using DMs, not enforced by the server: missed updates, old clients, or modified clients can leave members out of sync or continue sending DM copies. Closing or leaving does not erase existing messages.

## S3 deployment

The **Sync website to S3** GitHub Actions workflow copies tracked public website files to the existing `hbu2` bucket in `us-east-2` whenever `main` changes, and can also be run manually. It does not deploy backend code, alter bucket public-access settings, or delete S3 objects removed from GitHub. It will fail until the following one-time setup is complete:

1. In AWS IAM, add the OpenID Connect identity provider `https://token.actions.githubusercontent.com` with audience `sts.amazonaws.com` if it does not already exist. Note your AWS account ID.
2. Create an IAM role for **Web identity**, selecting that provider and audience. Edit its trust policy to the following, replacing `ACCOUNT_ID` with your AWS account ID:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [{
       "Effect": "Allow",
       "Principal": { "Federated": "arn:aws:iam::ACCOUNT_ID:oidc-provider/token.actions.githubusercontent.com" },
       "Action": "sts:AssumeRoleWithWebIdentity",
       "Condition": {
         "StringEquals": {
           "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
           "token.actions.githubusercontent.com:sub": "repo:rockystudios/HBU2:ref:refs/heads/main"
         }
       }
     }]
   }
   ```

3. Add this inline permissions policy to the role. It lets GitHub list and upload to `hbu2`, but not delete objects or manage the bucket:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [
       { "Effect": "Allow", "Action": ["s3:ListBucket", "s3:GetBucketLocation"], "Resource": "arn:aws:s3:::hbu2" },
       { "Effect": "Allow", "Action": ["s3:PutObject"], "Resource": "arn:aws:s3:::hbu2/*" }
     ]
   }
   ```

4. Copy the role ARN (not AWS access keys). In GitHub, open **Settings → Secrets and variables → Actions → Variables**, create `AWS_S3_ROLE_ARN`, and paste the ARN as its value.
5. In **Actions → Sync website to S3**, choose **Run workflow** on `main` and inspect the run. Future pushes to `main` deploy automatically. The bucket must already be configured to serve the website; this workflow does not change public access. The S3 website endpoint uses HTTP, not HTTPS.

## Home screen

Use **Show apps** to filter by category, and **Manage pins** to pin favorite apps to the front or view only pinned apps. Pins are saved in this browser on this device. Player-made apps appear in the Player apps category when installed; unavailable apps stay hidden.

On small screens, HBU adapts the app windows and controls automatically. In chat, use **Conversations** to switch chats; tap **Send** to send a message. Some embedded third-party games or apps may still require a keyboard or their own mobile support.

When HBU's tab is hidden, a privacy cover displays `assets/privacy.png` and is removed when the tab becomes visible again. The cover stays white if the image is missing or fails to load. Fullscreen is exited when possible so the cover can appear. Browsers control tab previews and may capture them before the page receives the visibility event; this is not a security or lock-screen feature.

HBU attempts to open in an **about:blank** tab automatically when loaded at the top level. If the previous HBU tab stays open, the new tab recommends closing it. While auto open is enabled, clicking the original page attempts to open another about:blank tab, including when a previous attempt was blocked; Settings controls remain available. Browsers can still block pop-ups; use **How to allow pop-ups** in HBU Settings for instructions. HBU requests focus for the new tab and tries to close the original after it loads, but browsers may block focus or closing tabs they did not open; close the original manually if needed. In **Settings**, choose **Disable auto open in about:blank** and confirm to turn it off on this browser; the same control can turn it back on. The preference is stored on the device and resets if site data is cleared.

An about:blank tab is not a privacy or security guarantee: the original site, network requests and browser or device monitoring may still be visible.

## Desktop tools

- **Calendar** saves events on this device and shows reminders while HBU is open. Missed reminders appear when it is next opened; no background or system notification is sent when the page is closed.
- **Music** plays audio files selected from your device without uploading them. The playlist is temporary and closing the app stops playback.
- **Weather** searches cities and retrieves current conditions from Open-Meteo. The selected location is stored locally; the city search and forecast requests are sent to Open-Meteo and require an internet connection.
- **Files** imports copies into the browser's IndexedDB storage (up to 20 MB per file) and can download or delete them. It cannot browse your device's filesystem or downloads folder. Download Notes exports the existing Notes app content as a text file.
- **Desktop** offers wallpaper presets and optional clock, next-event, and weather widgets. Choose Theme to follow the selected HBU theme.

These settings and files are device-local, not synchronized with an HBU account. Clearing site data removes them; browser storage quotas and private browsing may prevent saving. Export important files and notes separately.

## Paint

Paint includes separate brush and eraser size controls, a fill tool for connected areas, and Pick color to sample the canvas. Undo and redo retain up to 15 drawing, fill, or clear actions while the page is open. Save PNG downloads the canvas.

## Profiles and coin transfers

Run `supabase/all.sql` once in the Supabase SQL editor. No Edge Function update is needed. Open the Profiles app and enter a username to see their profile picture, follower count, and equipped nameplate background. HBU Social also shows profiles and up to 100 follower names. Profiles require login. Rewards is always available on the home screen; logged-in users can send positive whole-number coin amounts to another account. Transfers are atomic and cannot be undone. If a request cannot be confirmed, check your balance before trying again.

The current `supabase/all.sql` also formats existing and future social post bodies: first and last words and words longer than three characters start uppercase; other words start lowercase. URLs are left unchanged. This permanently rewrites existing post text, so back up the database before applying it. Comments, chat messages and app source code are not formatted.

Creators choose Game or Other app when publishing; only game names use the same capitalization rule. Older apps have no stored type and cannot be reliably classified automatically. In App Creator, select an existing game, choose Game and click Save type to format its name without republishing its code. Other apps remain unchanged.

Rocky can install and play public paid games for free, including daily-priced games, or use **Test** in the App Store to run one in a temporary window without installing it. Legacy apps without a type are also free for Rocky until classified; apps explicitly marked Other app retain their normal prices. Other users' prices are unchanged.

## Casino and streak rewards

Run `supabase/all.sql` once in the Supabase SQL editor. Coin Flip and Dice now have a 52% win chance, and Slots has a 52% chance of a matching payout. Daily spins award a larger streak bonus; every third streak day adds a milestone bonus, and every seventh streak day grants a random unowned name plate (or extra coins if all plates are already owned).

## What's New announcement

Run `supabase/all.sql` once in the Supabase SQL editor. The HBU What's New popup appears for signed-in users who have not dismissed that announcement on their account. It waits three seconds before allowing dismissal, and the dismissal is saved in Supabase so it does not reappear on another device.

## Owner presence tracker

The Owner app can monitor selected usernames and refresh their online status every 30 seconds. Online means HBU received a presence ping within the last two minutes. The selected username list is saved in the owner's current browser. This uses the existing `hbu_presence` table from `supabase/all.sql` and requires the updated `send-message` Edge Function.

The chat's active count uses the same presence data and counts signed-in accounts that pinged in the last two minutes, not guests or individual tabs. For existing installations, run `supabase/all.sql` once and deploy the updated `send-message` Edge Function. If the count says unavailable, check the Edge Function logs, database connectivity, and presence migration rather than interpreting it as zero users.

## Nameplates

New setups receive all nameplates from `supabase/all.sql`. For an existing setup, run `supabase/all.sql` once in the Supabase SQL editor to add ten more plates; it preserves existing plates and ownership. No Edge Function update is needed.

## Message archives

Run `supabase/all.sql` in the Supabase SQL editor after deploying the updated `send-message` function. New global chat messages keep the newest 100 in chat; older messages are moved atomically into owner-only JSON archives. Private messages are not archived. The Owner app can display, copy, and permanently delete each archive. If an archive changes after it is viewed, refresh and copy it again before deleting it.

The Owner app's auto-delete switch is off by default. Enabling it immediately and permanently removes all archives except the archive most recently written to (or the newest archive if that information is unavailable); it continues doing so as new messages are archived. It never deletes current chat or private messages. Download any archives you need before enabling it. Disabling it stops future automatic deletions but cannot restore deleted archives.

## Login troubleshooting

Login and signup use the `send-message` Edge Function. Open `connection-test.html` on the deployed site to test the account service and Supabase-hosted chat gateway from an affected browser. It makes one login attempt with a randomly generated nonexistent username and never uses a real account. Browser request failures may indicate a network, CORS, or blocking issue rather than a specific server failure.

Profile and follower reads, typing indicators, and clicker polling have separate, bounded gateway rate limits so routine traffic from people sharing a network does not consume other RPC budgets. Changes to these limits require deploying the updated `hbu-gateway` Edge Function; rate-limit errors still require waiting for the current minute's window to reset.

Animations are on by default. To reduce motion or follow the device's preference on one browser, open **Themes** and choose **Reduced motion** or **Use device setting** under Motion preference.

If SQL-backed apps report **HBU2 gateway authorization required**, the Supabase `hbu-gateway` function's `HBU_GATEWAY_TOKEN` does not match the database's stored hash (or the token is missing). Running app SQL again does not fix that. If you know the original 64-character hexadecimal gateway token, set it as the `HBU_GATEWAY_TOKEN` secret in Supabase Edge Functions and redeploy `hbu-gateway`; verify it matches the database. Do not share the token.

If the token is lost, rotate it during a maintenance window: generate a new 64-character hexadecimal token locally with `openssl rand -hex 32`. Set that raw token as the Supabase Edge Function secret `HBU_GATEWAY_TOKEN`, and, if the Cloudflare gateway is still used, update its matching secret too. Calculate its SHA-256 hash locally by running the command below and pasting the token when prompted; it is not echoed. In the Supabase SQL Editor update **only the hash**, replacing the placeholder with the 64-character hash printed before the dash:

```bash
read -r -s -p "Gateway token: " HBU_GATEWAY_TOKEN; printf '\n'; printf '%s' "$HBU_GATEWAY_TOKEN" | sha256sum; unset HBU_GATEWAY_TOKEN
```

```sql
update private.hbu_gateway_config
set token_sha256 = 'YOUR_SHA256_HASH', updated_at = now()
where singleton = true;
```

Confirm exactly one row was updated, redeploy `hbu-gateway`, and run `connection-test.html` again. Requests can fail between the secret and database updates. Do not paste the raw token into SQL or chat, and do not rerun `gateway-lockdown.sql` afterward: its fixed hash would overwrite the new one. `supabase/all.sql` preserves the configured hash.

If login reports that it cannot check password reset status, inspect the `send-message` Edge Function logs and Supabase project health, including the Data API and `hbu_reset_pending` RPC. Confirm project `xvkjvuxhawlljakfkllu` is active and its URL and publishable key are current. The Edge Function must be redeployed for changes to its code or logging to take effect; frontend deployment alone does not update it.

## Owner AI

The Rocky account can use Owner AI in the Owner app. It uses the same server-side `OPENAI_API_KEY` and model as App Creator, without using App Creator credits. It supports basic Markdown and copyable fenced code blocks. Recent conversation is sent to the AI provider with each request and is cleared on sign-out or with Clear conversation. Deploy the updated `send-message` Edge Function to enable it.
