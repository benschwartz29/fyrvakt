# Set up Fyrvakt with an agent

Copy everything in the box below and paste it into Claude Code, Codex or another coding agent that can run commands on your computer. It sets up your own bridge and tells you how to pair the app. You only need to sign in to Cloudflare when a browser window opens.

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

## What it does

`npm run setup` does the same thing if you run it yourself:

1. Signs you in to Cloudflare if needed.
2. Creates a D1 database and writes its id into `bridge/wrangler.toml`.
3. Creates the database tables and deploys the bridge as a Cloudflare Worker.
4. Creates the bridge's secret keys and saves them to `bridge/prod-secrets.txt`, readable only by you.
5. Prints your bridge address and how to pair.
