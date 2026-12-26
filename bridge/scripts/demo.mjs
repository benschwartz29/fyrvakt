// Sends sample data to a bridge as if it came from the agent. Also a working example
// of how an agent authenticates (and signs, if AGENT_SIGNING_SECRET is set).
//   npm run demo                         -> local dev bridge, keys from .dev.vars
//   BRIDGE_URL=... AGENT_API_KEY=... npm run demo
import { createHmac, randomBytes } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';

const url = (process.env.BRIDGE_URL || 'http://localhost:8787').replace(/\/$/, '');
const devVars = existsSync('.dev.vars') ? Object.fromEntries(readFileSync('.dev.vars', 'utf8').split('\n').filter(Boolean).map((l) => l.split(/=(.*)/s).slice(0, 2))) : {};
const key = process.env.AGENT_API_KEY || devVars.AGENT_API_KEY;
const signingSecret = process.env.AGENT_SIGNING_SECRET || devVars.AGENT_SIGNING_SECRET;

async function agent(method, path, data) {
  const body = data === undefined ? '' : JSON.stringify(data);
  const headers = { authorization: `Bearer ${key}`, 'content-type': 'application/json' };
  if (signingSecret) {
    const ts = Math.floor(Date.now() / 1000);
    const nonce = randomBytes(12).toString('base64url');
    headers['x-instinct-timestamp'] = String(ts);
    headers['x-instinct-nonce'] = nonce;
    headers['x-instinct-signature'] = 'sha256=' + createHmac('sha256', signingSecret).update(`${ts}.${nonce}.${method}.${path}.${body}`).digest('hex');
  }
  const res = await fetch(url + path, { method, headers, body: body || undefined });
  const json = await res.json();
  if (!res.ok) throw new Error(`${method} ${path} -> ${res.status} ${json.error}`);
  return json;
}

const at = (h, m = 0, dayOffset = 0) => {
  const d = new Date();
  d.setDate(d.getDate() + dayOffset);
  d.setHours(h, m, 0, 0);
  return d.toISOString();
};
const localDate = new Date().toLocaleDateString('en-CA');

const hoursFromNow = (h) => new Date(Date.now() + h * 3600_000).toISOString();
const dayDate = (offset) => { const d = new Date(); d.setDate(d.getDate() + offset); return d.toLocaleDateString('en-CA'); };
const on = (offset, h, m = 0) => at(h, m, offset);

await agent('PUT', '/agent/status', { state: 'working', label: 'Checking Populi', detail: 'Looking for new grades' });
await agent('PUT', '/agent/today', {
  date: localDate,
  headline: 'Midterm review this morning, rent notice needs a reply',
  summary: 'Econ 101 review session at 10. The landlord notice gives you 3 days, so reply today. Light afternoon: good time to study.',
  schedule: [
    { title: 'Gym', start: at(7), end: at(8) },
    { title: 'Econ 101 midterm review', start: at(10), end: at(11, 30), location: 'Library, Room 204', category: 'class', leave_by: at(9, 40) },
    { title: 'Lunch with Sam', start: at(12, 30), end: at(13, 30), location: 'Cafe on 5th' },
    { title: 'Study block', start: at(15), end: at(17), notes: 'Chapters 4–6' },
    // A demo item that is always coming up soon, so the leave-by banner shows.
    { title: 'Coffee shop shift', start: hoursFromNow(1), end: hoursFromNow(5), location: 'Bean There', category: 'shift', leave_by: hoursFromNow(0.4) },
  ],
});
await agent('PUT', '/agent/week', {
  days: [
    { date: dayDate(1), schedule: [
      { title: 'PSYC 210', start: on(1, 9), end: on(1, 10, 15), category: 'class' },
      { title: 'Bean There shift', start: on(1, 13), end: on(1, 18), category: 'shift' },
    ] },
    { date: dayDate(2), schedule: [
      { title: 'ECON 101', start: on(2, 10), end: on(2, 11, 15), category: 'class' },
      { title: 'Open mic set', start: on(2, 20), end: on(2, 21, 30), category: 'gig', location: 'The Parish' },
    ] },
    { date: dayDate(3), schedule: [{ title: 'Bean There shift', start: on(3, 7), end: on(3, 12), category: 'shift' }] },
    { date: dayDate(4), schedule: [
      { title: 'PSYC 210', start: on(4, 9), end: on(4, 10, 15), category: 'class' },
      { title: 'Wedding gig', start: on(4, 17), end: on(4, 23), category: 'gig' },
    ] },
  ],
});
await agent('POST', '/agent/updates', { kind: 'weather', title: 'Rain after 3 PM', body: 'Bring an umbrella if you head out for the study block.' });
await agent('POST', '/agent/updates', { kind: 'email', title: 'Landlord sent a 3-day notice', body: 'The notice to pay or give possession arrived this morning. I added a to-do to respond by Friday.', priority: 'urgent', notify: false });
await agent('POST', '/agent/updates', { kind: 'travel', title: 'Leave by 9:40 for the library', body: '18 min walk, or 6 min by bus #12.', priority: 'high', notify: false });
await agent('POST', '/agent/todos', { title: 'Reply to rent notice', notes: 'Confirm payment date with landlord', due_at: at(17, 0, 2), priority: 'urgent', external_id: 'demo-rent' });
await agent('POST', '/agent/todos', { title: 'Review Econ chapters 4–6', due_at: at(21), priority: 'high', external_id: 'demo-econ' });
await agent('POST', '/agent/todos', { title: 'Submit problem set 3', due_at: at(9, 0, -1), external_id: 'demo-pset' });
await agent('POST', '/agent/todos', { title: 'Book dentist appointment', external_id: 'demo-dentist' });
await agent('POST', '/agent/todos', { title: 'Read chapter 3', due_at: at(9, 0, 1), done: true, external_id: 'demo-read' });
console.log('Sent demo status, briefing, schedule, week, 3 updates and 5 to-dos to', url);
