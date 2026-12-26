// Renders every screen of the web app in a tiny fake DOM with realistic data, so a
// screen that throws (and would sit on "Loading…" in the real app) fails the tests.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

class El {
  constructor(tag) { this.tagName = tag; this.children = []; this.style = {}; this.dataset = {}; this.attrs = {}; this.classList = { add() {}, remove() {} }; }
  setAttribute(k, v) { this.attrs[k] = v; }
  addEventListener() {}
  append(...c) { this.children.push(...c); }
  replaceChildren(...c) { this.children = c; }
  focus() {} contains() { return false; } showModal() {} close() {} setPointerCapture() {}
}

function loadApp() {
  const document = {
    createElement: (t) => new El(t), createElementNS: (_, t) => new El(t), createTextNode: (t) => ({ text: String(t) }),
    getElementById: () => new El('div'), body: new El('body'), addEventListener() {}, activeElement: null, visibilityState: 'visible',
  };
  const ctx = {
    document, console: { ...console, error() {} }, Intl, Date, Math, JSON, Promise, URLSearchParams, atob, btoa,
    setTimeout: () => 0, setInterval: () => 0, clearTimeout() {}, clearInterval() {},
    navigator: { userAgent: 'node', platform: 'node', maxTouchPoints: 0 }, location: { search: '', protocol: 'https:', host: 'test' },
    history: { replaceState() {} }, localStorage: { getItem: () => null, setItem() {} }, matchMedia: () => ({ matches: true }),
    fetch: () => new Promise(() => {}), scrollTo() {}, scrollY: 0, addEventListener() {},
  };
  ctx.window = ctx;
  ctx.Node = El;
  vm.createContext(ctx);
  vm.runInContext(readFileSync(new URL('../public/app.js', import.meta.url), 'utf8'), ctx);
  return ctx;
}

const iso = (ms) => new Date(Date.now() + ms).toISOString();
const H = 3600_000;
const item = (title, startH, endH, extra = {}) => ({ title, start: iso(startH * H), end: iso(endH * H), all_day: false, location: null, notes: null, leave_by: null, category: null, ...extra });
const localDate = (d) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

function fixtures() {
  const schedule = [
    item('Past thing', -5, -4),
    item('Happening now', -0.5, 0.5, { category: 'class' }),
    item('Shift past midnight', 3, 9, { category: 'shift', leave_by: iso(2.5 * H) }),
    item('Gig to 11:59', 2, 8, { category: 'gig' }),
    item('Duplicate late item', 10, 10.5),
    item('Duplicate late item', 10, 10.5),
    { title: 'All day', start: null, end: null, all_day: true, location: null, notes: null, leave_by: null, category: 'other' },
  ];
  const days = Array.from({ length: 7 }, (_, i) => {
    const d = new Date(); d.setDate(d.getDate() + i);
    return { date: localDate(d), headline: null, summary: null, schedule: i === 1 ? [] : schedule, updated_at: null };
  });
  const todo = (id, title, dueH, extra = {}) => ({ id, external_id: null, title, notes: null, due_at: dueH === null ? null : iso(dueH * H), priority: 'normal', source: 'agent', done: false, completed_at: null, created_at: iso(-48 * H), updated_at: iso(-1 * H), snoozed_until: null, ...extra });
  return {
    week: { start: days[0].date, days, next: days[0].date, prev: days[0].date },
    today: { ...days[0], headline: 'H', summary: 'S', updated_at: iso(-H),
      updates: [{ id: 'u1', kind: 'alert', title: 'Urgent', body: 'b', priority: 'urgent', url: 'https://example.com', created_at: iso(-H), expires_at: iso(H), read: false, dismissed: false }],
      agent_status: { state: 'working', label: 'Checking Populi', detail: 'x', updated_at: iso(-20 * 60_000), stale: true } },
    todos: [
      todo('t1', 'Overdue', -26), todo('t2', 'Today', 2, { priority: 'urgent' }), todo('t3', 'Later', 24 * 9),
      todo('t4', 'No deadline', null), todo('t5', 'Snoozed', 5, { snoozed_until: iso(2 * H) }),
      todo('t6', 'Done early', 30, { done: true, completed_at: iso(-H) }),
    ],
    actions: [{ id: 'a1', type: 'ride_home', status: 'in_progress', open: true, note: 'Uber 6:12', created_at: iso(-600_000), updated_at: iso(-60_000) }],
    notes: [{ id: 'n1', text: 'note', due_at: null, created_at: iso(-H), handled: false, handled_at: null }],
    settings: { home: { label: 'Home', address: '1 Main St', lat: 30.27, lon: -97.74 }, reminder_lead_minutes: 60, reminder_lead_options: [0, 15, 60, 180, 1440], quiet_hours: { enabled: true, start: '23:00', end: '08:00' }, quiet_hours_now: false, timezone: 'America/Chicago' },
  };
}

for (const tz of ['America/Chicago', 'UTC']) {
  test(`every screen renders without throwing (${tz})`, () => {
    process.env.TZ = tz;
    const app = loadApp();
    app.__f = fixtures();
    for (const [tab, focus] of [['today', false], ['today', true], ['todos', false], ['week', false], ['map', false], ['settings', false]]) {
      assert.doesNotThrow(() => vm.runInContext(`
        Object.assign(state, { phase: 'app', tab: '${tab}', focus: ${focus}, weekStart: __f.week.start, week: __f.week,
          today: __f.today, todos: __f.todos, actions: __f.actions, notes: __f.notes, settings: __f.settings, lastSynced: Date.now() });
        ({ week: weekView, todos: todosView, settings: settingsView, map: mapView }[${JSON.stringify(tab)}] || todayView)();
      `, app), `${tab}${focus ? ' (focus)' : ''} threw`);
    }
    assert.doesNotThrow(() => vm.runInContext(`state.showDone = true; todosView(); installView(); pairView();`, app));
    // With a location and nearby results too.
    assert.doesNotThrow(() => vm.runInContext(`
      geo.pos = { lat: 30.27, lon: -97.74, accuracy: 20, at: Date.now() }; geo.status = 'ok';
      mapState.places = [{ id: 'n/1', name: 'Cafe', category: 'coffee', lat: 30.271, lon: -97.741, distance_m: 140, address: '2 Main', opening_hours: 'Mo-Fr 07:00-18:00', website: null }];
      mapView(); todayView(); homeCard(new Date());
    `, app));
  });
}

test('smart quick capture understands common date and time phrases', () => {
  process.env.TZ = 'America/Chicago';
  const app = loadApp();
  const run = (text, nowIso) => JSON.parse(vm.runInContext(`JSON.stringify((() => { const r = parseWhen(${JSON.stringify(text)}, new Date(${JSON.stringify(nowIso)})); return r && { title: r.title, due: r.due.toISOString() }; })())`, app));
  const NOW = '2026-10-16T10:00:00-05:00'; // Friday 10:00 AM Chicago
  assert.deepEqual(run('Call mom tomorrow 5pm', NOW), { title: 'Call mom', due: '2026-10-17T22:00:00.000Z' });
  assert.deepEqual(run('submit essay by friday', NOW), { title: 'submit essay', due: '2026-10-23T22:00:00.000Z' }, 'same weekday means next week');
  assert.deepEqual(run('pay rent mon', NOW), { title: 'pay rent', due: '2026-10-19T22:00:00.000Z' });
  assert.deepEqual(run('laundry tonight', NOW), { title: 'laundry', due: '2026-10-17T02:00:00.000Z' });
  assert.deepEqual(run('email Sam at 3', NOW), { title: 'email Sam', due: '2026-10-16T20:00:00.000Z' }, '"at 3" means 3 PM');
  assert.deepEqual(run('meds 9am', NOW), { title: 'meds', due: '2026-10-17T14:00:00.000Z' }, 'a time already passed today means tomorrow');
  assert.deepEqual(run('lunch with Ana noon', NOW), { title: 'lunch with Ana', due: '2026-10-16T17:00:00.000Z' });
  assert.deepEqual(run('check oven in 45 min', NOW), { title: 'check oven', due: '2026-10-16T15:45:00.000Z' });
  assert.deepEqual(run('study 7:30 pm wed', NOW), { title: 'study', due: '2026-10-22T00:30:00.000Z' });
  assert.equal(run('Read chapter 3', NOW), null, 'plain numbers stay in the title');
  assert.equal(run('Monday', NOW), null, 'a title that is only a date is kept as text');
  assert.equal(run('Buy milk', NOW), null);
  // Words that only look like dates stay in the title.
  assert.equal(run('Monday meeting notes', NOW), null);
  assert.equal(run('SAT prep', NOW), null);
  assert.equal(run('sun cream', NOW), null);
  assert.equal(run('Read The Sun article', NOW), null);
  assert.equal(run('Today show recap', NOW), null);
  assert.equal(run('take 2 a day vitamins', NOW), null, 'a bare "a" is not "am"');
  // …but they still work when used like dates.
  assert.deepEqual(run('meeting notes by monday', NOW), { title: 'meeting notes', due: '2026-10-19T22:00:00.000Z' });
  assert.deepEqual(run('call mom today 4pm', NOW), { title: 'call mom', due: '2026-10-16T21:00:00.000Z' });
  assert.deepEqual(run('report this fri', NOW), { title: 'report', due: '2026-10-16T22:00:00.000Z' }, '"this fri" on a Friday is today');
  assert.deepEqual(run('report next fri', NOW), { title: 'report', due: '2026-10-23T22:00:00.000Z' });
  assert.deepEqual(run('lunch sat noon', NOW), { title: 'lunch', due: '2026-10-17T17:00:00.000Z' });
  assert.equal(run('alarm 13pm', NOW), null);
});
