# Instinct Companion

A phone app your Instinct agent controls: a **Today** screen (briefing, schedule, live updates), a **to-do list with deadlines**, and push notifications for urgent updates and upcoming deadlines.

**It costs nothing.** The app is a web app you add to your iPhone's Home Screen. It opens full-screen like a normal app and gets real push notifications. You don't need the App Store, an Apple Developer account or Xcode, and it never expires. The bridge it talks to runs on Cloudflare's free plan.

```
 Instinct (hosted agent) ──HTTPS + API key (+ optional HMAC)──▶  Bridge (Cloudflare Worker + D1)  ◀──HTTPS + private cookie──  iPhone Home Screen app
          ▲                                                       │   serves the app, sends push
          └──────────── signed webhooks: todo.completed, todo.created, update.read …
```

- `bridge/`: Cloudflare Worker with a D1 database. It also serves the web app (`bridge/public/`).
- `ios/`: optional native SwiftUI app (only worth it with a paid Apple Developer account).
- **Note Taker** (separate app) can connect like the watch and send lecture/meeting notes; the agent reads them with `listLectureNotes` / `getLectureNote` (see AGENT-API-CHANGES.md, v5).

## Security model

| Link | Protection |
| --- | --- |
| Agent → bridge | `Authorization: Bearer AGENT_API_KEY` (256-bit, constant-time compare). Optionally `AGENT_SIGNING_SECRET`: every request must also carry an HMAC-SHA256 signature over timestamp, method, path and body. Signatures older than 5 minutes or already used are rejected. |
| Bridge → agent | Webhooks signed with `WEBHOOK_SECRET` (`X-Instinct-Signature: sha256=…` over `${timestamp}.${body}`), sent to https URLs only. |
| Phone ↔ bridge | HTTPS only. The phone pairs with a one-time code (50 bits, 10-minute expiry, single use, stored hashed) and gets its own 256-bit key. The key lives in an **HttpOnly, Secure, SameSite=Strict cookie**, so page scripts can't read it and other sites can't use it. Every write also requires a same-origin `Origin` header plus a custom header (CSRF guard). The server stores only a SHA-256 hash of the key. |
| Push | Standard Web Push. Messages are **end-to-end encrypted** to the phone (RFC 8291) and signed with the bridge's VAPID key, so Apple relays them without being able to read them. The bridge only sends to real push services (Apple, Google, Mozilla, Microsoft), never to arbitrary URLs. |
| Web app | Strict Content-Security-Policy (no inline or third-party scripts, no framing). All agent text is rendered as text, never as HTML. |
| Separation | The agent key, phone keys and admin secret each work only on their own routes. The agent can't pair phones. Unpairing revokes a phone's key immediately. |

## 1. Deploy the bridge (one time, ~5 minutes, free)

You need a free Cloudflare account (no credit card) and Node.js on your computer.

```bash
cd bridge
npm install
npx wrangler login                       # opens Cloudflare in your browser
npx wrangler d1 create instinct-bridge   # copy the database_id it prints into wrangler.toml
npm run deploy                           # creates tables + deploys; prints https://instinct-bridge.<you>.workers.dev
npm run secrets:prod                     # generates + uploads all keys, prints the ones you need ONCE (save them)
```

Edit `TIMEZONE` in `wrangler.toml` if you're not on US Central time, then run `npm run deploy` again.

## 2. Put the app on your iPhone

1. On your iPhone, open **Safari** and go to `https://instinct-bridge.<you>.workers.dev`.
2. Tap **Share** (on newer iOS it's in the **☰** or **•••** menu) → **View More** if needed → **Add to Home Screen** → **Add**.
3. Open **Instinct** from your Home Screen. Pair it from there, not from Safari: the Home Screen app has its own storage.
4. On your computer, run:
   ```bash
   BRIDGE_URL=https://instinct-bridge.<you>.workers.dev npm run pair
   ```
   Then enter the code in the app.
5. In the app: **Settings → Turn on notifications → Allow**, then **Send a test notification**.

Push needs iOS 16.4 or newer, and only works in the Home Screen app, not in a Safari tab.

## 3. Connect Instinct

In Instinct's custom tools / actions / API settings:

- **Import tools from OpenAPI:** `https://instinct-bridge.<you>.workers.dev/openapi.json`
- **Auth:** Bearer token = your `AGENT_API_KEY`
- **Webhook (optional):** if Instinct gives you a webhook URL, run `npx wrangler secret put WEBHOOK_URL` and paste it. Instinct then hears when you complete, add or edit to-dos on your phone. Verify `X-Instinct-Signature` with `WEBHOOK_SECRET`.
- **Request signing (optional, stronger):** if Instinct can sign requests with HMAC, run `npx wrangler secret put AGENT_SIGNING_SECRET`. See `scripts/demo.mjs` for the exact format.

Suggested instructions for the agent:

> Each morning call `setToday` with a one-line headline, a short summary and today's schedule. Throughout the day use `postUpdate` for things I need to know (priority `high`/`urgent` only when I should act now; those send a push). Add tasks with `createTodo` with a deadline (`due_at`), and use your own id as `external_id` so you never create duplicates. Call `getContext` first to see what I've already done.

Agent endpoints: `GET /agent/context`, `PUT /agent/today`, `POST /agent/updates`, `DELETE /agent/updates/{id}`, `GET|POST /agent/todos`, `PATCH|DELETE /agent/todos/{id}`.

## Notifications

- **Urgent agent updates** (`priority: high` or `urgent`, or `notify: true`) push immediately.
- **Deadline reminders** are sent by the bridge (checked every minute): one at your chosen lead time (Settings: at the deadline, or 15 min, 1 h, 3 h or 1 day before), and one when it's due. Changing a deadline re-arms its reminders.
- The app icon badge shows how many to-dos are overdue or due today.

## Free-tier limits (plenty for one person)

Cloudflare Workers free: 100,000 requests/day. The app polls every 20 s only while it's open (about 360 requests per hour of screen time), and the reminder check runs about 1,440 times a day. D1 free: 5 GB storage, 5 million reads/day.

## Local development

```bash
cd bridge
npm run secrets:dev   # writes .dev.vars (incl. push keys)
npm run dev           # http://localhost:8787 (open it in the iOS Simulator's Safari)
npm run demo          # sends sample briefing, updates and to-dos as the agent
npm run pair          # pairing code
npm test              # end-to-end: auth, signatures, replay, pairing, cookies/CSRF, sync, webhooks, encrypted push, reminders
```

Admin: `GET /admin/devices` lists paired phones; `DELETE /admin/devices/{id}` revokes one (Bearer `ADMIN_SECRET`).

## Maps

The **Map** tab uses free OpenStreetMap data, with no API keys and no cost:

- Your location (only after you tap, and iOS asks first), your home, and today's places on a map.
- **Nearby:** coffee, food, study spots, groceries, pharmacy, transit, ATM, gas, gym and parking, with distance and a walking or driving estimate.
- **One-tap directions** in Apple Maps or Google Maps (Settings → Places & directions).
- Schedule items with a `location` get directions, and the agent can send exact `lat`/`lon`.
- **Get me home** can include your pickup location (Settings switch) and your saved home address, so the assistant sees both in `GET /agent/actions`.

**Privacy:** the phone asks the bridge, and the bridge asks OpenStreetMap, so OpenStreetMap never sees your phone. Nearby searches use a position rounded to about 100 m, and nothing about your location is stored except a pickup you chose to send with a ride request.

**Limits:** the free OpenStreetMap search servers are sometimes overloaded. The bridge tries three of them, caches results for 30 minutes, and falls back to the last results for your area; if all of that fails, the app says so and you can retry a minute later.

## Apple Watch app (`watch/`)

A standalone watchOS app (watchOS 10+) that talks to the bridge over HTTPS on its own (Wi-Fi, cellular or through your iPhone):

- **Home:** what Instinct is doing, your ride status, a "Leave by" countdown, your next deadline with a **Done** button, and **Get me home**.
- **Deadlines:** your open to-dos with countdowns; tap one to check it off (Undo for 10 seconds).
- **Watch-face complications:** *Next up* (next deadline countdown, or "Leave by" when it's close) in circular, corner, inline and rectangular sizes, and *Get me home* (tap → confirm).
- **Pairing:** the watch shows an 8-character code; enter it on your iPhone in **Instinct → Settings → Apple Watch**. The code expires in 10 minutes, works once, and can only be approved from an already-paired phone. The watch then gets its own key, stored in its Keychain. Unpair from the watch, or revoke it like any device.

Notifications from the Home Screen app already show up on your watch when your iPhone is locked; you don't need the watch app for that.

### Install on your watch (free, needs Xcode)

1. Xcode → Settings → Accounts → sign in with your Apple ID (free works).
2. Plug in your iPhone (with the watch paired to it), and turn on **Developer Mode** on both the iPhone and the watch (Settings → Privacy & Security). Keep the watch on its charger, near the phone and unlocked.
3. Open `watch/InstinctWatch.xcodeproj`. For **both** targets (InstinctWatch and InstinctWatchWidgets): Signing & Capabilities → pick your team. If the bundle ID or App Group (`group.com.benschwartz.instinct`) is taken, change it in both targets and in `watch/Shared/Models.swift`.
4. Choose your Apple Watch as the run destination → **Run**. The first install to a watch can take several minutes.
5. Open Instinct on the watch, then pair it from your iPhone as described above.
6. Add complications: long-press the watch face → Edit → Complications → Instinct.

With a free Apple ID, apps you install yourself stop opening after 7 days; reconnect and press Run again to renew. A paid account ($99/yr) removes that.

## Optional: native iPhone app

`ios/` has a SwiftUI version that uses the same bridge. It needs Xcode, and with a free Apple ID it stops opening after 7 days and can't receive push. With a paid Apple Developer account ($99/yr), add the Push Notifications capability and set `APNS_KEY_P8`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` and `APNS_ENV`. The web app above does everything without that.

## Mac app

`mac/InstinctMac.xcodeproj` builds **Instinct for Mac** (macOS 14+). It shares its code with the iPhone app (`widgets/App` and `watch/Shared`), so a fix in one shows up in both.

- Window with a sidebar: Today, Deadlines, Week, Workspace (app.instinct.com), Map (Apple Maps) and Settings. ⌘1–⌘6 switch sections, ⌘R syncs, ⇧⌘H is Get me home.
- Menu bar item: next deadline countdown, what's next on your schedule, top to-dos (click to check off), new updates, quick capture and Get me home.
- Closing the window keeps Instinct running in the menu bar, so it keeps syncing every 20 seconds and shows deadline reminders and urgent alerts as normal Mac notifications.
- Settings → **Open Instinct when I log in**.

Build and install:

```bash
cd mac
xcodebuild -project InstinctMac.xcodeproj -scheme Instinct -configuration Release -destination 'platform=macOS' -derivedDataPath build -allowProvisioningUpdates build
# Update in place (don't delete first): a fresh copy breaks the Dock's pinned tile.
rsync -a --delete build/Build/Products/Release/Instinct.app/ /Applications/Instinct.app/
rm -rf build/Build/Products   # so macOS only knows the copy in Applications
```

Pair it like the watch: it shows a code; enter it in the web app (or the iPhone app) under **Settings → Apple Watch & widgets**. Unlike the iPhone app, the Mac app doesn't expire after 7 days.

Debug builds accept `-serverURL http://localhost:8787` and `-snapshotDir <folder>` (saves the window to `window.png` every 2 seconds, for checking the UI without screen-recording rights).

## Everyday features (iPhone and Mac apps)

**Notifications** (all scheduled on the device, free, no push account):
- Deadline reminders with **Mark done**, **Snooze 1 hour** and **Tomorrow morning** buttons. Long-press on iPhone, or use them on Apple Watch.
- **Leave-by alerts**: 10 minutes before and at leave time, with a **Directions** button (uses your Getting around choice, including Lime scooter).
- **Morning summary** at a time you pick (default 8:00): first event, what's due, anything overdue.
- Important and urgent updates from Instinct, with **Mark read**.
- Settings → Notifications has a toggle for each, plus **Send a test notification**.

**Siri, Shortcuts and the Action button.** Say or search:
- "Add a to-do in Instinct" (understands "tomorrow 5pm", "!" for high, "!!" for urgent)
- "What's next in Instinct"
- "Get me home with Instinct" (asks before sending)
- "Send a note to Instinct"
- "Show my deadlines in Instinct"

**Home Screen quick actions** (long-press the app icon): New To-Do, Note to Instinct, Get Me Home, Deadlines (shows what's overdue / due today).

**To-dos**
- Quick capture: "pay rent friday !!" → urgent, due Friday 5 PM. Chips show what was understood.
- Delete has **Undo** (it's only sent after a few seconds).
- **Move overdue to tomorrow** (Overdue header in Deadlines, Due today on Today, or Go menu on Mac), with Undo.
- Tap a to-do anywhere to edit it; **+** on each Week day adds one due that day.
- **Offline**: new to-dos, notes and check-offs made without signal are kept on the device and sent automatically when you're back online.

**Mac extras**: ⌘N new to-do, ⇧⌘N note to Instinct, **⌃⌥Space quick capture from any app** (Settings to turn off), clicking the Dock icon reopens the window.

## Automatic weekly renewal (free Apple account)

With a free Apple ID, the iPhone and Apple Watch apps stop opening 7 days after Xcode made their signing profile. Building again doesn't help, because Xcode keeps reusing that profile until it runs out. `tools/auto-reinstall.sh` renews them for you from your Mac:

- At login and every 4 hours it checks the profiles Xcode has saved for Instinct. It only ever touches Instinct's (`com.benschwartz.instinct.widgets`, `com.benschwartz.instinct.watchapp` and their widgets).
- Once one has less than 3 days left, it moves the old profiles aside (kept for 30 days in `~/Library/Application Support/InstinctAutoReinstall/old-profiles`), rebuilds the app so Xcode makes fresh 7-day ones, and installs it over Wi-Fi.
- When it's done you get a Mac notification like "Instinct renewed on your iPhone — works until Saturday, Oct 31."
- If it can't reach your iPhone (or watch) and the app has less than a day left, it reminds you, at most every 12 hours, and keeps trying for 10 minutes so you can unlock it right then.
- The Mac app doesn't expire, so it's left alone.

**What you need to do:** renewal starts 3 days before the app would expire and is tried every 4 hours, so it only needs one of those checks to find your iPhone unlocked near the Mac (same Wi-Fi), with the Mac awake and you logged in. Using your phone at your desk now and then is enough. For the watch, keep it unlocked (on its charger is easiest) with your iPhone nearby. Xcode has to stay signed in to your Apple ID (Xcode → Settings → Accounts).

Turn it on (once):

```bash
tools/install-auto-reinstall.sh
```

macOS may say a background item ("zsh") was added; that's this. If you move the project folder, run it again.

Check on it:

```bash
tail -n 30 ~/Library/Logs/InstinctAutoReinstall.log
tools/auto-reinstall.sh --dry-run   # shows the expiry dates and what it would do; changes nothing
```

The last build's full output is in `~/Library/Application Support/InstinctAutoReinstall/build-iphone.log` (or `build-watch.log`).

Renew right now (iPhone unlocked next to the Mac):

```bash
tools/auto-reinstall.sh --force                 # iPhone and watch
tools/auto-reinstall.sh --force --only iphone   # just one: iphone or watch
```

Turn it off:

```bash
tools/install-auto-reinstall.sh --uninstall
```

A paid Apple Developer account ($99/yr) makes the profiles last a year, so you wouldn't need this, and it lets the iPhone app get instant push notifications from your agent instead of alerts that arrive when the app syncs.
