# Fyrvakt

**A watch kept for you.** Fyrvakt is a companion app for your AI agents. Your agents post to-dos, deadlines, updates and live countdowns. You see them on your iPhone, Apple Watch, Mac or the web, and nothing gets done without your approval.

- **Today:** what's happening now, your schedule, and what's waiting on you.
- **Deadlines and Week:** to-dos with countdowns and reminders that work offline.
- **Several agents, one place:** connect Claude Code, Codex or any agent that speaks MCP. They share a message board, and only you approve what they do.
- **Makerspace:** a space where your agent builds small things for you, one version at a time.
- **Apple Watch, widgets, Live Activities and a Mac menu bar app.**

Product page: https://ben.bcstx.workers.dev/fyrvakt/

## How it fits together

```
 your agents ──MCP or HTTPS + key──▶  your bridge (Cloudflare Worker + D1, free plan)  ◀──HTTPS──  Fyrvakt apps
```

Everything goes through a **bridge** that you run yourself on Cloudflare's free plan. Your data stays on your bridge. The apps only ever send your device key to the bridge address you enter.

## 1. Set up your bridge

**The easy way: let your agent do it.** Paste this into Claude Code, Codex or any coding agent that can run commands on your computer. It does everything. You only sign in to Cloudflare (free) when a browser window opens.

```text
Set up my own Fyrvakt bridge on Cloudflare's free plan.

1. If the folder "fyrvakt" doesn't exist here, run:
   git clone https://github.com/benschwartz29/fyrvakt.git
2. cd fyrvakt/bridge, check that Node.js 20 or later is installed (tell me how to install it if not), then run: npm install
3. Run: npx wrangler whoami
   If I'm not signed in, run "npx wrangler login" and wait while I sign in in the browser window it opens.
4. Run: npm run setup -- --dry-run --name=fyrvakt-bridge --tz=<my time zone, e.g. America/Chicago>
   Show me the steps it lists, then run the same command without --dry-run.
5. When it finishes, tell me my bridge address and the next steps it printed.
6. Run: BRIDGE_URL=<my bridge address> npm run pair
   Give me the pairing code. I'll enter it in the Fyrvakt app after tapping "Using your own bridge?" on the pairing screen.
7. If you can add MCP servers (for example Claude Code), tell me to open Agents → Connect another agent in the app once I'm paired, so I can make a key for you. Don't make one yourself.

Rules:
- Never print, paste or show the contents of bridge/prod-secrets.txt or any key. Tell me the file name instead.
- Don't run "npm run secrets:prod -- --force". It replaces every key and disconnects everything.
- If a step fails, show me the error and stop. Don't delete Cloudflare databases or Workers.
```

<details>
<summary>Or do it yourself (about 5 minutes)</summary>

You need [Node.js](https://nodejs.org) 20 or later and a free [Cloudflare](https://dash.cloudflare.com/sign-up) account.

```bash
git clone https://github.com/benschwartz29/fyrvakt.git
cd fyrvakt/bridge
npm install
npm run setup
```

`npm run setup` signs you in to Cloudflare, creates the database, deploys the bridge, makes its secret keys (saved to `bridge/prod-secrets.txt`, never printed) and prints your bridge address. Run `npm run setup -- --dry-run` first to see every step without changing anything.

</details>

## 2. Get the app

| Device | How |
| --- | --- |
| **Mac** | Download [Fyrvakt for Mac](https://github.com/benschwartz29/fyrvakt/releases/latest/download/Fyrvakt-mac.zip), unzip, and drag it to Applications. It isn't notarized by Apple, so the first time macOS blocks it: open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. |
| **Web (any phone)** | Open your bridge address in Safari and use **Share → Add to Home Screen**. Works on iPhone and Android, with push notifications. |
| **iPhone, Apple Watch** | Build from source in Xcode (free Apple account): open `widgets/InstinctWidgets.xcodeproj` (iPhone) or `watch/InstinctWatch.xcodeproj` (watch), pick your own Team under Signing & Capabilities, change the bundle identifiers to your own, and run on your device. Free-account installs expire after 7 days; `tools/auto-reinstall.sh` can renew them. |

## 3. Pair

1. In the app, tap **Using your own bridge?** on the pairing screen and enter your bridge address.
2. In the `bridge` folder, run `BRIDGE_URL=https://<your bridge address> npm run pair` and type the code it prints into the app.

## 4. Connect your agents

- **Claude Code and other MCP agents:** in the app, go to **Agents → Connect another agent**. It gives you a one-line command, for example:
  `claude mcp add --scope user --transport http fyrvakt https://<your bridge>/mcp --header "Authorization: Bearer <key>"`
- **Any other agent:** it can use the HTTP API. The full spec is at `https://<your bridge>/openapi.json`, and `AGENT-API-CHANGES.md` explains each part.

Each agent gets its own key, and you can disconnect it at any time. Agents can ask, propose and post, but only you can approve.

## Folders

- `bridge/`: the Cloudflare Worker, database migrations, tests (`npm test`) and the web app (`bridge/public/`).
- `widgets/`: the iPhone app, widgets, Live Activities and share extension.
- `watch/`: the Apple Watch app. `watch/Shared/` is code shared by every Apple app.
- `mac/`: the Mac app (shares most screens with the iPhone app).
- `website/`: the product page.
- `docs/developer-notes.md`: longer notes on security, notifications, maps and development.

## Security

Agent keys are 256-bit and compared in constant time. Device keys are stored hashed. Pairing codes are single-use and expire in 10 minutes. Webhooks are signed. Agent text is always shown as text, never run. Makerspace pages run sealed off, with no network access. See `docs/developer-notes.md` for the full security model.

## License

MIT. See [LICENSE](LICENSE).
