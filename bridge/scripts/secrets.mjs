// Generates strong random secrets for the bridge.
//   npm run secrets:dev   -> writes .dev.vars for `npm run dev` (local only)
//   npm run secrets:prod  -> uploads fresh secrets to Cloudflare and prints the ones you need
import { generateKeyPairSync, randomBytes } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const mode = process.argv[2];
const force = process.argv.includes('--force');
const secret = () => randomBytes(32).toString('base64url');

// P-256 key pair for Web Push (VAPID): public key as raw point, private key as PKCS#8.
function vapidKeys() {
  const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const jwk = publicKey.export({ format: 'jwk' });
  const raw = Buffer.concat([Buffer.from([4]), Buffer.from(jwk.x, 'base64url'), Buffer.from(jwk.y, 'base64url')]);
  return {
    VAPID_PUBLIC_KEY: raw.toString('base64url'),
    VAPID_PRIVATE_KEY: privateKey.export({ type: 'pkcs8', format: 'der' }).toString('base64url'),
  };
}

const values = { AGENT_API_KEY: secret(), ADMIN_SECRET: secret(), WEBHOOK_SECRET: secret(), ...vapidKeys() };

if (mode === 'dev') {
  // Keep existing values; only add what's missing (unless --force).
  const existing = existsSync('.dev.vars') && !force
    ? Object.fromEntries(readFileSync('.dev.vars', 'utf8').split('\n').filter(Boolean).map((l) => l.split(/=(.*)/s).slice(0, 2)))
    : {};
  const merged = { ...values, ...existing };
  writeFileSync('.dev.vars', Object.entries(merged).map(([k, v]) => `${k}=${v}`).join('\n') + '\n', { mode: 0o600 });
  console.log('Wrote .dev.vars (local secrets).');
} else if (mode === 'prod') {
  // Re-running this would silently replace every key: the agent would lose access and every
  // phone would stop getting notifications (push subscriptions are tied to the old push key).
  let existing = [];
  try {
    existing = JSON.parse(execFileSync('npx', ['wrangler', 'secret', 'list', '--format', 'json', '-c', 'wrangler.toml'], { encoding: 'utf8' })).map((x) => x.name);
  } catch {}
  if (existing.length && !force) {
    console.error(`Secrets already exist (${existing.join(', ')}). Nothing changed.`);
    console.error('To rotate ALL keys (agent key, admin key, webhook key and push keys) run: npm run secrets:prod -- --force');
    console.error('After rotating: update the key in Instinct and turn notifications off/on again on each phone.');
    process.exit(1);
  }
  const dir = mkdtempSync(join(tmpdir(), 'instinct-'));
  const file = join(dir, 'secrets.json');
  try {
    writeFileSync(file, JSON.stringify(values), { mode: 0o600 });
    execFileSync('npx', ['wrangler', 'secret', 'bulk', file, '-c', 'wrangler.toml'], { stdio: 'inherit' });
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
  // Saved to a private file (owner-only permissions) rather than printed, so the keys
  // don't end up in terminal scrollback or logs. Move them to a password manager.
  const lines = [
    '# Instinct bridge production secrets. Keep private; move to a password manager.',
    `# Created ${new Date().toISOString()}`,
    '',
    '# Paste into Instinct as the Bearer token for the bridge:',
    `AGENT_API_KEY=${values.AGENT_API_KEY}`,
    '',
    '# Give to Instinct only if it verifies webhook signatures:',
    `WEBHOOK_SECRET=${values.WEBHOOK_SECRET}`,
    '',
    '# Only for `npm run pair` / admin. Never give this to the agent:',
    `ADMIN_SECRET=${values.ADMIN_SECRET}`,
    '',
  ];
  writeFileSync('prod-secrets.txt', lines.join('\n'), { mode: 0o600 });
  console.log('\nSecrets uploaded to Cloudflare and saved to bridge/prod-secrets.txt (only you can read it).');
  console.log('Move them into a password manager, then delete that file.');
} else {
  console.error('usage: node scripts/secrets.mjs dev|prod [--force]');
  process.exit(1);
}
