// Creates a one-time code (valid 10 minutes) for pairing your iPhone.
//   npm run pair                                  -> local dev bridge (reads .dev.vars)
//   BRIDGE_URL=https://instinct-bridge.<you>.workers.dev npm run pair
import { existsSync, readFileSync } from 'node:fs';
import { createInterface } from 'node:readline';

const url = (process.env.BRIDGE_URL || 'http://localhost:8787').replace(/\/$/, '');
let parsed;
try {
  parsed = new URL(url);
} catch {
  console.error(`BRIDGE_URL is not a valid URL: ${url}`);
  process.exit(1);
}
// Exact hostname match: "http://localhost.evil.example" must not count as local.
const isLocal = ['localhost', '127.0.0.1', '[::1]'].includes(parsed.hostname);
if (parsed.protocol !== 'https:' && !isLocal) {
  console.error('Refusing to send the admin key over plain http. Use your https:// bridge address.');
  process.exit(1);
}

function fromSecretsFile() {
  const file = isLocal ? '.dev.vars' : 'prod-secrets.txt';
  if (!existsSync(file)) return null;
  const m = /^ADMIN_SECRET=(.+)$/m.exec(readFileSync(file, 'utf8'));
  return m ? m[1].trim() : null;
}

function askHidden(question) {
  return new Promise((resolve) => {
    const rl = createInterface({ input: process.stdin, output: process.stdout });
    rl._writeToOutput = (s) => { if (s.includes(question)) process.stdout.write(s); };
    rl.question(question, (answer) => { rl.close(); process.stdout.write('\n'); resolve(answer.trim()); });
  });
}

const adminSecret = process.env.ADMIN_SECRET || fromSecretsFile() || (await askHidden('ADMIN_SECRET: '));
const res = await fetch(`${url}/admin/pairing-codes`, {
  method: 'POST',
  headers: { authorization: `Bearer ${adminSecret}` },
});
const body = await res.json().catch(() => ({}));
if (!res.ok) {
  console.error(`Failed (${res.status}): ${body.error ?? 'unknown error'}`);
  process.exit(1);
}
console.log(`\n  Server:       ${url}`);
console.log(`  Pairing code: ${body.code}`);
console.log(`  Expires:      ${new Date(body.expires_at).toLocaleTimeString()}\n`);
console.log('Enter both in the Fyrvakt app on your iPhone. The code works once.');
