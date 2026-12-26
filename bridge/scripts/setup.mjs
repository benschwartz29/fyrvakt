// One-command setup for your own Fyrvakt bridge on Cloudflare (the free plan is enough).
//   npm run setup               -> asks two questions, then creates, configures and deploys everything
//   npm run setup -- --dry-run  -> shows what it would do without changing anything
//   npm run setup -- --name=my-bridge --tz=Europe/London   -> no questions (for agents and scripts)
//
// It: signs you in to Cloudflare (if needed), creates the database, writes wrangler.toml,
// deploys the bridge, creates its secret keys (saved to prod-secrets.txt, never printed)
// and tells you how to pair the app.
import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { createInterface } from 'node:readline/promises';

const dry = process.argv.includes('--dry-run');
const CONFIG = 'wrangler.toml';

if (!existsSync(CONFIG) || !existsSync('src/index.ts')) {
  console.error('Run this from the bridge folder:  cd bridge && npm install && npm run setup');
  process.exit(1);
}

const say = (s = '') => console.log(s);
const step = (n, s) => say(`\n${n}. ${s}`);

/** Runs a command and returns its output. In a dry run, only prints it. */
function run(cmd, args, { capture = true, interactive = false } = {}) {
  say(`   $ ${cmd} ${args.join(' ')}`);
  if (dry) return '';
  if (interactive) {
    const r = spawnSync(cmd, args, { stdio: 'inherit' });
    if (r.status !== 0) throw new Error(`${cmd} ${args[0]} failed`);
    return '';
  }
  try {
    return execFileSync(cmd, args, { encoding: 'utf8', stdio: capture ? ['inherit', 'pipe', 'pipe'] : 'inherit' });
  } catch (e) {
    const out = `${e.stdout ?? ''}${e.stderr ?? ''}`.trim();
    throw new Error(out || e.message);
  }
}

const flag = (k) => process.argv.find((a) => a.startsWith(`--${k}=`))?.split('=').slice(1).join('=');
// Without a terminal (an agent or script running this), never wait for typing: use flags or defaults.
const rl = process.stdin.isTTY ? createInterface({ input: process.stdin, output: process.stdout }) : null;
async function ask(q, fallback, given) {
  if (given) return given;
  if (!rl) { say(`${q}: ${fallback}`); return fallback; }
  const a = (await rl.question(`${q} [${fallback}]: `)).trim();
  return a || fallback;
}

say('Fyrvakt bridge setup' + (dry ? ' (dry run: nothing will change)' : ''));

// 1. Cloudflare sign-in
step(1, 'Checking your Cloudflare sign-in');
let signedIn = false;
try {
  const who = run('npx', ['wrangler', 'whoami', '-c', CONFIG]);
  signedIn = dry || !/not authenticated|You are not/i.test(who);
} catch { signedIn = false; }
if (!signedIn) {
  say('   A browser window opens so you can sign in (or make a free account).');
  run('npx', ['wrangler', 'login'], { interactive: true });
}

// 2. Questions
step(2, 'Two quick questions');
const rawName = await ask('   Name for your bridge (letters, numbers, dashes)', 'fyrvakt-bridge', flag('name'));
const name = rawName.toLowerCase().replace(/[^a-z0-9-]/g, '-').replace(/^-+|-+$/g, '').slice(0, 54) || 'fyrvakt-bridge';
const tz = await ask('   Your time zone', Intl.DateTimeFormat().resolvedOptions().timeZone || 'America/Chicago', flag('tz'));
rl?.close();
try { new Intl.DateTimeFormat('en', { timeZone: tz }); } catch {
  console.error(`"${tz}" isn't a time zone name. Use one like America/Chicago or Europe/London.`);
  process.exit(1);
}

// 3. Database
step(3, 'Creating the database');
let dbId = '';
try {
  const out = run('npx', ['wrangler', 'd1', 'create', name, '-c', CONFIG]);
  dbId = (/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i.exec(out) || [])[0] || '';
} catch (e) {
  if (!/already exists/i.test(e.message)) throw e;
  say('   A database with that name already exists; using it.');
  const list = JSON.parse(run('npx', ['wrangler', 'd1', 'list', '--json', '-c', CONFIG]) || '[]');
  dbId = list.find((d) => d.name === name)?.uuid || '';
}
if (!dbId && !dry) { console.error('Could not find the new database id. Run `npx wrangler d1 list` and paste it into wrangler.toml.'); process.exit(1); }

// 4. Config
step(4, `Writing ${CONFIG}`);
let toml = readFileSync(CONFIG, 'utf8');
toml = toml
  .replace(/^name = ".*"$/m, `name = "${name}"`)
  .replace(/^database_name = ".*"$/m, `database_name = "${name}"`)
  .replace(/^database_id = ".*"$/m, `database_id = "${dbId || '<filled in by setup>'}"`)
  .replace(/^TIMEZONE = ".*"$/m, `TIMEZONE = "${tz}"`);
if (dry) say(`   (would set name, database and TIMEZONE = ${tz})`);
else writeFileSync(CONFIG, toml);

// 5. Deploy
step(5, 'Setting up the database tables and deploying');
run('npx', ['wrangler', 'd1', 'migrations', 'apply', 'DB', '--remote', '-c', CONFIG], { capture: false });
const deployOut = run('npx', ['wrangler', 'deploy', '-c', CONFIG]);
const url = (/https:\/\/[^\s]+\.workers\.dev/.exec(deployOut) || [])[0] || `https://${name}.<your-subdomain>.workers.dev`;

// 6. Secrets
step(6, 'Creating secret keys');
if (existsSync('prod-secrets.txt') && !dry) {
  say('   prod-secrets.txt already exists, so the keys were left as they are.');
} else {
  run('node', ['scripts/secrets.mjs', 'prod'], { capture: false });
}

say(`
Done. Your bridge is at:
  ${url}

Next:
  1. In the Fyrvakt app, tap "Using your own bridge?" on the pairing screen and enter that address.
  2. Get a pairing code (valid 10 minutes) and type it into the app:
       BRIDGE_URL=${url} npm run pair
  3. Give your agent the bridge address and the AGENT_API_KEY from prod-secrets.txt
     (or, once paired, use Agents > Connect another agent in the app to make a key for it).
     MCP agents like Claude Code connect to ${url}/mcp

Keep prod-secrets.txt private and move it to a password manager.`);
