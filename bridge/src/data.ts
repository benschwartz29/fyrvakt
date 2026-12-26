import { newId } from './crypto';
import { pruneAsksAndAlerts } from './asks';
import { pruneMapPlaces } from './mapPlaces';
import { pruneTravelLegs } from './travel';
import { pruneChanges } from './changes';
import { pruneRecords, refuseSecrets } from './records';
import { LIVE_LAYOUTS, LiveLayout, findPreset } from './presets';
import {
  Body,
  Env,
  HttpError,
  PRIORITIES,
  Priority,
  bool,
  httpsUrl,
  iso,
  localMinutes,
  oneOf,
  plain,
  requiredStr,
  str,
  time,
} from './lib';

const DAY = 86_400_000;
const tzOf = (env: Env) => env.TIMEZONE || 'America/Chicago';

// ---- To-dos ----------------------------------------------------------------

interface TodoRow {
  id: string;
  external_id: string | null;
  title: string;
  notes: string | null;
  due_at: number | null;
  priority: Priority;
  source: 'agent' | 'user';
  done: number;
  completed_at: number | null;
  created_at: number;
  updated_at: number;
  snoozed_until: number | null;
  a_course?: string | null;
  a_time_known?: number | null;
  a_completion?: string | null;
}

export const todoOut = (r: TodoRow) => ({
  id: r.id,
  external_id: r.external_id,
  title: r.title,
  notes: r.notes,
  due_at: iso(r.due_at),
  priority: r.priority,
  source: r.source,
  done: Boolean(r.done),
  completed_at: iso(r.completed_at),
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
  /** New (additive): hidden from the phone's lists and reminders until this time. */
  snoozed_until: iso(r.snoozed_until),
  /** New (v5): the assignment linked to this deadline, if any. */
  assignment: r.a_course ? { course: r.a_course, due_time_known: r.a_time_known === 1, completion: r.a_completion ?? 'unknown' } : null,
  /** New (v5): never show this as late or missing (only the date is known, or it's submitted and not confirmed). */
  no_late_label: r.a_course ? r.a_time_known === 0 || r.a_completion === 'submitted_unconfirmed' : false,
});
export type Todo = ReturnType<typeof todoOut>;

export interface TodoPatch {
  title?: string;
  notes?: string | null;
  due_at?: number | null;
  priority?: Priority;
  done?: boolean;
  snoozed_until?: number | null;
}

/** Only keys present in the body are returned, so PATCH can tell "absent" from "clear". */
export function parseTodoPatch(b: Body, creating: boolean, tz?: string): TodoPatch {
  const p: TodoPatch = {};
  if (creating || 'title' in b) p.title = requiredStr(b.title, 'title', 300);
  if ('notes' in b) p.notes = str(b.notes, 'notes', 4000);
  if ('due_at' in b) p.due_at = time(b.due_at, 'due_at', tz, true);
  if ('snoozed_until' in b) {
    p.snoozed_until = time(b.snoozed_until, 'snoozed_until', tz);
    if (p.snoozed_until && p.snoozed_until > Date.now() + 30 * DAY) throw new HttpError(400, 'snoozed_until can be at most 30 days ahead');
  }
  if ('priority' in b) p.priority = oneOf(b.priority, 'priority', PRIORITIES, 'normal');
  if ('done' in b) p.done = bool(b.done, 'done', false);
  return p;
}

async function getTodoRow(env: Env, id: string): Promise<TodoRow | null> {
  return env.DB.prepare('SELECT * FROM todos WHERE id = ? AND deleted_at IS NULL').bind(id).first<TodoRow>();
}

export async function getTodo(env: Env, id: string): Promise<Todo> {
  const row = await getTodoRow(env, id);
  if (!row) throw new HttpError(404, 'To-do not found');
  return todoOut(row);
}

export async function listTodos(env: Env, includeDone: boolean): Promise<Todo[]> {
  // Open items first, soonest deadline first (no deadline last); then recently completed.
  const recentDone = Date.now() - 7 * 86_400_000;
  const { results } = await env.DB.prepare(
    `SELECT t.*, a.course AS a_course, a.due_time_known AS a_time_known, a.completion AS a_completion
     FROM todos t LEFT JOIN assignments a ON a.todo_id = t.id
     WHERE t.deleted_at IS NULL AND (t.done = 0 OR (? AND t.completed_at >= ?))
     ORDER BY t.done, t.due_at IS NULL, t.due_at, t.created_at LIMIT 500`,
  )
    .bind(includeDone ? 1 : 0, recentDone)
    .all<TodoRow>();
  return results.map(todoOut);
}

export async function createTodo(
  env: Env,
  p: TodoPatch,
  source: 'agent' | 'user',
  externalId: string | null = null,
  revive = false,
): Promise<{ todo: Todo; created: boolean; deleted?: boolean }> {
  const now = Date.now();
  const id = newId('todo');
  const done = p.done ?? false;
  // Insert, or do nothing if this external_id already exists (atomic, so two syncs can't race into a 500).
  const res = await env.DB.prepare(
    `INSERT INTO todos (id, external_id, title, notes, due_at, priority, source, done, completed_at, created_at, updated_at, snoozed_until)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT (external_id) DO NOTHING`,
  )
    .bind(id, externalId, p.title!, p.notes ?? null, p.due_at ?? null, p.priority ?? 'normal', source, done ? 1 : 0, done ? now : null, now, now, p.snoozed_until ?? null)
    .run();
  if (res.meta.changes) return { todo: await getTodo(env, id), created: true };

  const existing = await env.DB.prepare('SELECT * FROM todos WHERE external_id = ?').bind(externalId).first<TodoRow & { deleted_at: number | null }>();
  if (!existing) throw new HttpError(409, 'Could not save the to-do, try again');
  if (existing.deleted_at !== null && !revive) {
    // Deleted on purpose: re-syncing the same item must not bring it back (send "revive": true to override).
    return { todo: todoOut(existing), created: false, deleted: true };
  }
  if (existing.deleted_at !== null) {
    await env.DB.prepare('UPDATE todos SET deleted_at = NULL, updated_at = ? WHERE id = ?').bind(now, existing.id).run();
  }
  return { todo: await updateTodo(env, existing.id, p), created: false };
}

export async function updateTodo(env: Env, id: string, p: TodoPatch): Promise<Todo> {
  const row = await getTodoRow(env, id);
  if (!row) throw new HttpError(404, 'To-do not found');
  const sets: string[] = [];
  const vals: unknown[] = [];
  for (const k of ['title', 'notes', 'due_at', 'priority', 'snoozed_until'] as const) {
    if (k in p) {
      sets.push(`${k} = ?`);
      vals.push(p[k] ?? null);
    }
  }
  if ('due_at' in p && (p.due_at ?? null) !== row.due_at) {
    // New deadline -> its reminders should fire again.
    sets.push('early_reminded_at = NULL', 'due_reminded_at = NULL');
  }
  if ('snoozed_until' in p && (p.snoozed_until ?? null) !== row.snoozed_until) sets.push('snooze_notified_at = NULL');
  if (p.done !== undefined && p.done !== Boolean(row.done)) {
    sets.push('done = ?', 'completed_at = ?');
    vals.push(p.done ? 1 : 0, p.done ? Date.now() : null);
  }
  if (sets.length) {
    sets.push('updated_at = ?');
    vals.push(Date.now());
    await env.DB.prepare(`UPDATE todos SET ${sets.join(', ')} WHERE id = ?`).bind(...vals, id).run();
  }
  return getTodo(env, id);
}

export async function deleteTodo(env: Env, id: string): Promise<Todo> {
  const todo = await getTodo(env, id);
  const now = Date.now();
  await env.DB.prepare('UPDATE todos SET deleted_at = ?, updated_at = ? WHERE id = ?').bind(now, now, id).run();
  return todo;
}

// ---- Live updates ----------------------------------------------------------

interface UpdateRow {
  id: string;
  kind: string;
  title: string;
  body: string | null;
  priority: Priority;
  url: string | null;
  created_at: number;
  expires_at: number | null;
  read_at: number | null;
  dismissed_at: number | null;
  delivered_at: number | null;
}

export const updateOut = (r: UpdateRow) => ({
  id: r.id,
  kind: r.kind,
  title: r.title,
  body: r.body,
  priority: r.priority,
  url: r.url,
  created_at: iso(r.created_at),
  expires_at: iso(r.expires_at),
  read: r.read_at !== null,
  /** New (additive): swiped away on the phone. */
  dismissed: r.dismissed_at !== null,
  /**
   * New (v5): what can actually be measured. saved_at = on the bridge; received_by_phone_at = the phone downloaded it;
   * opened_at = opened in the app. Whether it was shown on screen can't be measured, so it's always "unknown".
   */
  delivery: { saved_at: iso(r.created_at), received_by_phone_at: iso(r.delivered_at), shown: 'unknown', opened_at: iso(r.read_at) },
});
export type Update = ReturnType<typeof updateOut>;

export function parseUpdate(b: Body, tz?: string) {
  const kind = str(b.kind, 'kind', 40) ?? 'info';
  if (!/^[a-z][a-z0-9_]*$/.test(kind)) throw new HttpError(400, 'kind must be lowercase letters, digits or _');
  const priority = oneOf(b.priority, 'priority', PRIORITIES, 'normal');
  return {
    kind,
    title: requiredStr(b.title, 'title', 300),
    body: str(b.body, 'body', 4000),
    priority,
    url: httpsUrl(b.url, 'url'),
    expires_at: time(b.expires_at, 'expires_at', tz),
    // Default: buzz the phone only for things that matter.
    notify: bool(b.notify, 'notify', priority === 'high' || priority === 'urgent'),
  };
}

export async function createUpdate(env: Env, u: ReturnType<typeof parseUpdate>): Promise<Update> {
  const id = newId('upd');
  await env.DB.prepare(
    'INSERT INTO updates (id, kind, title, body, priority, url, created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
  )
    .bind(id, u.kind, u.title, u.body, u.priority, u.url, Date.now(), u.expires_at)
    .run();
  const row = await env.DB.prepare('SELECT * FROM updates WHERE id = ?').bind(id).first<UpdateRow>();
  return updateOut(row!);
}

/** Unexpired updates, newest first. The phone feed hides dismissed ones; the agent sees them flagged. */
export async function listUpdates(env: Env, limit = 50, includeDismissed = false): Promise<Update[]> {
  const { results } = await env.DB.prepare(
    `SELECT * FROM updates WHERE (expires_at IS NULL OR expires_at > ?) AND (? OR dismissed_at IS NULL)
     ORDER BY created_at DESC LIMIT ?`,
  )
    .bind(Date.now(), includeDismissed ? 1 : 0, limit)
    .all<UpdateRow>();
  return results.map(updateOut);
}

async function setUpdateField(env: Env, id: string, sql: string, ...vals: unknown[]): Promise<Update> {
  await env.DB.prepare(`UPDATE updates SET ${sql} WHERE id = ?`).bind(...vals, id).run();
  const row = await env.DB.prepare('SELECT * FROM updates WHERE id = ?').bind(id).first<UpdateRow>();
  if (!row) throw new HttpError(404, 'Update not found');
  return updateOut(row);
}

export const markUpdateUnread = (env: Env, id: string) => setUpdateField(env, id, 'read_at = NULL');
export const dismissUpdate = (env: Env, id: string) =>
  setUpdateField(env, id, 'dismissed_at = COALESCE(dismissed_at, ?), read_at = COALESCE(read_at, ?)', Date.now(), Date.now());
export const restoreUpdate = (env: Env, id: string) => setUpdateField(env, id, 'dismissed_at = NULL');

/** The phone just downloaded the current updates. */
export async function markUpdatesDelivered(env: Env): Promise<void> {
  const now = Date.now();
  await env.DB.prepare('UPDATE updates SET delivered_at = ? WHERE delivered_at IS NULL AND created_at <= ?').bind(now, now).run();
}

export async function markAllUpdatesRead(env: Env): Promise<number> {
  const res = await env.DB.prepare('UPDATE updates SET read_at = ? WHERE read_at IS NULL AND dismissed_at IS NULL').bind(Date.now()).run();
  return res.meta.changes;
}

export async function markUpdateRead(env: Env, id: string): Promise<Update> {
  await env.DB.prepare('UPDATE updates SET read_at = COALESCE(read_at, ?) WHERE id = ?').bind(Date.now(), id).run();
  const row = await env.DB.prepare('SELECT * FROM updates WHERE id = ?').bind(id).first<UpdateRow>();
  if (!row) throw new HttpError(404, 'Update not found');
  return updateOut(row);
}

export async function deleteUpdate(env: Env, id: string): Promise<void> {
  const res = await env.DB.prepare('DELETE FROM updates WHERE id = ?').bind(id).run();
  if (!res.meta.changes) throw new HttpError(404, 'Update not found');
}

// ---- Day briefing + schedule ----------------------------------------------

export interface ScheduleItem {
  /** New (v5): stable id. Kept across re-syncs (matched by id, then source_id, then title and start). */
  id: string;
  /** New (v5, optional): the id in the calendar this came from. */
  source_id: string | null;
  title: string;
  start: string | null;
  end: string | null;
  all_day: boolean;
  location: string | null;
  notes: string | null;
  /** New (additive): when to leave to get there on time. */
  leave_by: string | null;
  /** New (additive): class, shift, gig or anything else (shown as "other"). */
  category: string | null;
  /** New (additive, optional): exact coordinates for the map. Otherwise the app looks up `location`. */
  lat: number | null;
  lon: number | null;
  /** New (v5): the end time is a guess, not a confirmed end. */
  end_is_placeholder: boolean;
  /** New (v5): a deadline with a date but no time. start and end stay empty: no time is invented. */
  date_only: boolean;
  /** New (v5): a measured travel time (e.g. from Apple Maps), kept apart from a planning buffer. */
  travel_minutes: number | null;
  travel_source: string | null;
  buffer_minutes: number | null;
  /** New (v5): goes up by one on every change; send it back as if_revision to refuse stale writes. */
  revision: number;
  /** New (v5): the user changed this item on the phone. Agent re-syncs keep the user's version. */
  edited_by_user_at: string | null;
  /** New (v5): the agent sent something different for an item the user edited. Nothing was replaced. */
  conflict: { agent: Partial<ScheduleItem> | null; removed_by_agent: boolean; at: string } | null;
}

type ParsedItem = Omit<ScheduleItem, 'id' | 'revision' | 'edited_by_user_at' | 'conflict'> & { id: string | null };

function coordField(v: unknown, field: string, limit: number): number | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'number' || !Number.isFinite(v) || Math.abs(v) > limit) throw new HttpError(400, `${field} must be a number between -${limit} and ${limit}`);
  return v;
}

function minutesField(v: unknown, field: string): number | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'number' || !Number.isInteger(v) || v < 0 || v > 1440) throw new HttpError(400, `${field} must be whole minutes from 0 to 1440`);
  return v;
}

const ITEM_ID = /^[A-Za-z0-9_-]{1,64}$/;

function parseItem(raw: unknown, f: string, tz?: string): ParsedItem {
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) throw new HttpError(400, `${f} must be an object`);
  const item = raw as Body;
  const id = str(item.id, `${f}.id`, 64);
  if (id && !ITEM_ID.test(id)) throw new HttpError(400, `${f}.id may only use letters, digits, - and _`);
  const dateOnly = bool(item.date_only, `${f}.date_only`, false);
  if (dateOnly && (item.start != null || item.end != null)) throw new HttpError(400, `${f}: a date_only item has no start or end`);
  const travel = minutesField(item.travel_minutes, `${f}.travel_minutes`);
  return {
    id,
    source_id: str(item.source_id, `${f}.source_id`, 200),
    title: requiredStr(item.title, `${f}.title`, 300),
    start: iso(time(item.start, `${f}.start`, tz)),
    end: iso(time(item.end, `${f}.end`, tz)),
    all_day: bool(item.all_day, `${f}.all_day`, false),
    location: str(item.location, `${f}.location`, 300),
    notes: str(item.notes, `${f}.notes`, 2000),
    leave_by: iso(time(item.leave_by, `${f}.leave_by`, tz)),
    category: category(item.category, `${f}.category`),
    lat: coordField(item.lat, `${f}.lat`, 90),
    lon: coordField(item.lon, `${f}.lon`, 180),
    end_is_placeholder: bool(item.end_is_placeholder, `${f}.end_is_placeholder`, false),
    date_only: dateOnly,
    travel_minutes: travel,
    travel_source: travel === null ? null : (plain(item.travel_source, `${f}.travel_source`, 40) ?? 'measured'),
    buffer_minutes: minutesField(item.buffer_minutes, `${f}.buffer_minutes`),
  };
}

const sameKey = (it: { title: string; start: string | null; end: string | null; all_day: boolean }) =>
  `${it.title.toLowerCase()}|${it.start}|${it.end}|${it.all_day}`;

function sortItems<T extends { all_day: boolean; date_only?: boolean; start: string | null }>(items: T[]): T[] {
  const rank = (i: T) => (i.all_day ? 0 : i.date_only ? 1 : 2);
  return items.sort((a, b) => rank(a) - rank(b) || (a.start ?? '').localeCompare(b.start ?? ''));
}

/** Validates a schedule. Ids are assigned when it's merged into the stored day. */
export function parseSchedule(v: unknown, tz?: string): ParsedItem[] {
  if (v === undefined || v === null) return [];
  if (!Array.isArray(v)) throw new HttpError(400, 'schedule must be an array');
  if (v.length > 100) throw new HttpError(400, 'schedule can have at most 100 items');
  const items = v.map((raw, i) => parseItem(raw, `schedule[${i}]`, tz));
  // Drop exact duplicates (same title and times) that agents sometimes send twice.
  const seen = new Set<string>();
  return sortItems(items.filter((it) => (seen.has(sameKey(it)) ? false : (seen.add(sameKey(it)), true))));
}

function category(v: unknown, field: string): string | null {
  const c = str(v, field, 30)?.toLowerCase() ?? null;
  if (c && !/^[a-z][a-z0-9_]*$/.test(c)) throw new HttpError(400, `${field} must be a simple word like class, shift or gig`);
  return c;
}

/** Older stored items predate the newer fields (and ids); always return the full shape. */
const normalizeItem = (i: Partial<ScheduleItem> & { title: string }, date: string, n: number): ScheduleItem => ({
  id: i.id ?? `sch_${date.replace(/-/g, '')}_${n}`,
  source_id: i.source_id ?? null,
  title: i.title,
  start: i.start ?? null,
  end: i.end ?? null,
  all_day: i.all_day ?? false,
  location: i.location ?? null,
  notes: i.notes ?? null,
  leave_by: i.leave_by ?? null,
  category: i.category ?? null,
  lat: i.lat ?? null,
  lon: i.lon ?? null,
  end_is_placeholder: i.end_is_placeholder ?? false,
  date_only: i.date_only ?? false,
  travel_minutes: i.travel_minutes ?? null,
  travel_source: i.travel_source ?? null,
  buffer_minutes: i.buffer_minutes ?? null,
  revision: i.revision ?? 1,
  edited_by_user_at: i.edited_by_user_at ?? null,
  conflict: i.conflict ?? null,
});

/** Stored days from before the dedupe fix may still contain duplicates. */
function dedupeStored(items: ScheduleItem[]): ScheduleItem[] {
  const seen = new Set<string>();
  return items.filter((it) => (seen.has(sameKey(it)) ? false : (seen.add(sameKey(it)), true)));
}

interface DayRow {
  date: string;
  headline: string | null;
  summary: string | null;
  schedule: string;
  updated_at: number;
  revision: number;
}

const dayOut = (date: string, row: DayRow | null) => ({
  date,
  headline: row?.headline ?? null,
  summary: row?.summary ?? null,
  schedule: row ? dedupeStored((JSON.parse(row.schedule) as ScheduleItem[]).map((i, n) => normalizeItem(i, date, n))) : [],
  updated_at: iso(row?.updated_at),
  /** New (v5): send back as if_revision to refuse the write if the day changed since you read it. */
  revision: row?.revision ?? 0,
});
export type Day = ReturnType<typeof dayOut>;

export async function getDay(env: Env, date: string): Promise<Day> {
  return dayOut(date, await env.DB.prepare('SELECT * FROM days WHERE date = ?').bind(date).first<DayRow>());
}

/** Fields that count as "different" when comparing the agent's version with the user's. */
const COMPARED = ['title', 'start', 'end', 'all_day', 'location', 'date_only', 'end_is_placeholder'] as const;
type Comparable = Pick<ScheduleItem, (typeof COMPARED)[number]>;
const differs = (a: Comparable, b: Comparable) => COMPARED.some((k) => (a[k] ?? null) !== (b[k] ?? null));
const strip = (i: ScheduleItem | ParsedItem): Omit<ParsedItem, 'id'> => {
  const { id: _i, ...rest } = i as ParsedItem & Partial<ScheduleItem>;
  delete rest.revision, delete rest.edited_by_user_at, delete rest.conflict;
  return rest;
};

/**
 * Merges what the agent sent into the stored day. Items keep their ids. An item the user edited on the phone
 * is never replaced or removed by a re-sync: it's kept and flagged with a conflict if the agent's copy differs.
 */
function mergeSchedule(stored: ScheduleItem[], incoming: ParsedItem[], now: number) {
  const used = new Set<string>();
  const find = (p: ParsedItem) =>
    stored.find((s) => !used.has(s.id) && p.id !== null && s.id === p.id) ??
    stored.find((s) => !used.has(s.id) && p.source_id !== null && s.source_id === p.source_id) ??
    stored.find((s) => !used.has(s.id) && sameKey(s) === sameKey(p));
  const conflicts: ScheduleItem[] = [];
  const out: ScheduleItem[] = incoming.map((p) => {
    const m = find(p);
    if (!m) return { ...p, id: p.id ?? newId('sch'), revision: 1, edited_by_user_at: null, conflict: null };
    used.add(m.id);
    if (m.edited_by_user_at) {
      if (!differs(m, p)) return m.conflict ? { ...m, conflict: null, revision: m.revision + 1 } : m;
      const kept = { ...m, revision: m.revision + 1, conflict: { agent: strip(p), removed_by_agent: false, at: new Date(now).toISOString() } };
      conflicts.push(kept);
      return kept;
    }
    const next = { ...p, id: m.id, revision: m.revision, edited_by_user_at: null, conflict: null };
    return JSON.stringify(strip(next)) === JSON.stringify(strip(m)) ? m : { ...next, revision: m.revision + 1 };
  });
  for (const s of stored) {
    if (used.has(s.id) || !s.edited_by_user_at) continue;
    const kept = { ...s, revision: s.revision + 1, conflict: { agent: null, removed_by_agent: true, at: new Date(now).toISOString() } };
    conflicts.push(kept);
    out.push(kept);
  }
  return { items: sortItems(out), conflicts };
}

function ifRevision(b: Body, current: number, what: string) {
  if (b.if_revision === undefined || b.if_revision === null) return;
  if (typeof b.if_revision !== 'number') throw new HttpError(400, 'if_revision must be a number');
  if (b.if_revision !== current) throw new HttpError(409, `${what} changed since you read it (now revision ${current}). Read it again and retry`);
}

/** Fields present in the body replace what's stored; absent fields are kept. */
async function prepareDay(env: Env, date: string, b: Body) {
  const cur = await getDay(env, date);
  ifRevision(b, cur.revision, `Day ${date}`);
  const headline = 'headline' in b ? str(b.headline, 'headline', 300) : cur.headline;
  const summary = 'summary' in b ? str(b.summary, 'summary', 8000) : cur.summary;
  const now = Date.now();
  const merged = 'schedule' in b ? mergeSchedule(cur.schedule, parseSchedule(b.schedule, tzOf(env)), now) : { items: cur.schedule, conflicts: [] };
  return { stmt: writeDay(env, date, headline, summary, merged.items, cur.revision, now), conflicts: merged.conflicts };
}

/** Only writes if nobody else wrote the day in between (the revision still matches). */
function writeDay(env: Env, date: string, headline: string | null, summary: string | null, items: ScheduleItem[], revision: number, now: number) {
  return env.DB.prepare(
    `INSERT INTO days (date, headline, summary, schedule, updated_at, revision) VALUES (?, ?, ?, ?, ?, 1)
     ON CONFLICT (date) DO UPDATE SET headline = excluded.headline, summary = excluded.summary,
       schedule = excluded.schedule, updated_at = excluded.updated_at, revision = days.revision + 1
     WHERE days.revision = ?`,
  ).bind(date, headline, summary, JSON.stringify(items), now, revision);
}

export async function putDay(env: Env, date: string, b: Body) {
  const { stmt, conflicts } = await prepareDay(env, date, b);
  const res = await stmt.run();
  if (!res.meta.changes) throw new HttpError(409, `Day ${date} changed while saving. Read it again and retry`);
  return { ...(await getDay(env, date)), conflicts };
}

/** All-or-nothing: every day is validated before anything is written. */
export async function putDays(env: Env, days: { date: string; body: Body }[]) {
  const prepared: Awaited<ReturnType<typeof prepareDay>>[] = [];
  for (const d of days) prepared.push(await prepareDay(env, d.date, d.body));
  const results = await env.DB.batch(prepared.map((p) => p.stmt));
  if (results.some((r) => !r.meta.changes)) throw new HttpError(409, 'A day changed while saving. Read the week again and retry');
  return Promise.all(days.map(async (d, i) => ({ ...(await getDay(env, d.date)), conflicts: prepared[i].conflicts })));
}

// ---- Schedule items, one at a time --------------------------------------------------------

async function findItem(env: Env, id: string): Promise<{ day: Day; item: ScheduleItem }> {
  // Items made before ids existed have derived ids (sch_YYYYMMDD_n), found by their date.
  const legacy = /^sch_(\d{4})(\d{2})(\d{2})_\d+$/.exec(id);
  const { results } = legacy
    ? await env.DB.prepare('SELECT * FROM days WHERE date = ?').bind(`${legacy[1]}-${legacy[2]}-${legacy[3]}`).all<DayRow>()
    : await env.DB.prepare('SELECT * FROM days WHERE instr(schedule, ?) > 0').bind(`"id":"${id}"`).all<DayRow>();
  for (const row of results) {
    const day = dayOut(row.date, row);
    const item = day.schedule.find((i) => i.id === id);
    if (item) return { day, item };
  }
  throw new HttpError(404, 'Schedule item not found');
}

const localDate = (env: Env, isoTime: string) => new Intl.DateTimeFormat('en-CA', { timeZone: tzOf(env) }).format(new Date(isoTime));

async function saveItems(env: Env, day: Day, items: ScheduleItem[]) {
  const res = await writeDay(env, day.date, day.headline, day.summary, sortItems(items), day.revision, Date.now()).run();
  if (!res.meta.changes) throw new HttpError(409, `Day ${day.date} changed while saving. Read it again and retry`);
}

export async function getScheduleItem(env: Env, id: string) {
  const { day, item } = await findItem(env, id);
  return { date: day.date, day_revision: day.revision, item };
}

export async function createScheduleItem(env: Env, date: string, b: Body) {
  const day = await getDay(env, date);
  ifRevision(b, day.revision, `Day ${date}`);
  const p = parseItem(b, 'item', tzOf(env));
  if (p.id && day.schedule.some((i) => i.id === p.id)) throw new HttpError(409, 'An item with that id already exists on this day');
  const item: ScheduleItem = { ...p, id: p.id ?? newId('sch'), revision: 1, edited_by_user_at: null, conflict: null };
  await saveItems(env, day, [...day.schedule, item]);
  return getScheduleItem(env, item.id);
}

/**
 * Changes one item. Fields you leave out are kept. `if_revision` (the item's revision) refuses a stale write.
 * The agent can't overwrite an item the user edited unless it says so with `override_user_edit: true`.
 * Changing `start` to another day moves the item to that day.
 */
export async function patchScheduleItem(env: Env, id: string, b: Body, by: 'agent' | 'user') {
  const { day, item } = await findItem(env, id);
  ifRevision(b, item.revision, 'This item');
  if (by === 'agent' && item.edited_by_user_at && b.override_user_edit !== true) {
    throw new HttpError(409, 'The user edited this item on their phone. Send override_user_edit: true to replace their change, or leave it');
  }
  const { if_revision: _r, override_user_edit: _o, id: _id, ...fields } = b;
  const p = parseItem({ ...strip(item), ...fields }, 'item', tzOf(env));
  const next: ScheduleItem = {
    ...p,
    id,
    revision: item.revision + 1,
    edited_by_user_at: by === 'user' ? new Date().toISOString() : item.edited_by_user_at,
    conflict: by === 'agent' ? null : item.conflict,
  };
  const target = next.start && !next.all_day ? localDate(env, next.start) : day.date;
  if (target === day.date) {
    await saveItems(env, day, day.schedule.map((i) => (i.id === id ? next : i)));
  } else {
    // Added to the new day first: if the second write fails, the item exists twice rather than not at all.
    const to = await getDay(env, target);
    await saveItems(env, to, [...to.schedule, next]);
    await saveItems(env, await getDay(env, day.date), (await getDay(env, day.date)).schedule.filter((i) => i.id !== id));
  }
  return getScheduleItem(env, id);
}

export async function deleteScheduleItem(env: Env, id: string, ifRev: string | null, by: 'agent' | 'user') {
  const { day, item } = await findItem(env, id);
  if (ifRev !== null) ifRevision({ if_revision: Number(ifRev) }, item.revision, 'This item');
  if (by === 'agent' && item.edited_by_user_at) {
    // Not deleted: flagged so the user decides.
    const kept = { ...item, revision: item.revision + 1, conflict: { agent: null, removed_by_agent: true, at: new Date().toISOString() } };
    await saveItems(env, day, day.schedule.map((i) => (i.id === id ? kept : i)));
    return { deleted: false, item: kept };
  }
  await saveItems(env, day, day.schedule.filter((i) => i.id !== id));
  return { deleted: true, item };
}

/** The user settles a conflict: keep their version, or take the agent's (which may mean removing it). */
export async function resolveScheduleConflict(env: Env, id: string, keep: 'mine' | 'agent') {
  const { day, item } = await findItem(env, id);
  if (!item.conflict) return { date: day.date, day_revision: day.revision, item };
  if (keep === 'mine') {
    await saveItems(env, day, day.schedule.map((i) => (i.id === id ? { ...i, conflict: null, revision: i.revision + 1 } : i)));
    return getScheduleItem(env, id);
  }
  if (item.conflict.removed_by_agent || !item.conflict.agent) {
    await saveItems(env, day, day.schedule.filter((i) => i.id !== id));
    return { date: day.date, day_revision: day.revision + 1, item: null };
  }
  const agentVersion: ScheduleItem = { ...normalizeItem({ ...item.conflict.agent, title: item.conflict.agent.title ?? item.title }, day.date, 0), id, revision: item.revision + 1 };
  await saveItems(env, day, day.schedule.map((i) => (i.id === id ? agentVersion : i)));
  return getScheduleItem(env, id);
}

export function addDays(date: string, n: number): string {
  const [y, m, d] = date.split('-').map(Number);
  return new Date(Date.UTC(y, m - 1, d + n)).toISOString().slice(0, 10);
}

/** `count` consecutive days starting at `start` (YYYY-MM-DD). */
export async function getWeek(env: Env, start: string, count = 7) {
  const dates = Array.from({ length: count }, (_, i) => addDays(start, i));
  return { start, days: await Promise.all(dates.map((d) => getDay(env, d))) };
}

// ---- Quick-capture notes ---------------------------------------------------------

interface NoteRow {
  id: string;
  text: string;
  due_at: number | null;
  created_at: number;
  handled_at: number | null;
}

const noteOut = (r: NoteRow) => ({
  id: r.id,
  text: r.text,
  due_at: iso(r.due_at),
  created_at: iso(r.created_at),
  handled: r.handled_at !== null,
  handled_at: iso(r.handled_at),
});

/** With a request_id, sending the same note twice (a retry) returns the first one: `created` is false. */
export async function createNote(env: Env, b: Body, requestId: string | null = null) {
  const id = newId('note');
  const text = requiredStr(b.text, 'text', 2000);
  refuseSecrets(text, 'text', false);
  const res = await env.DB.prepare('INSERT INTO notes (id, text, due_at, created_at, client_request_id) VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING')
    .bind(id, text, time(b.due_at, 'due_at', tzOf(env), true), Date.now(), requestId)
    .run();
  if (!res.meta.changes && requestId) {
    const first = await env.DB.prepare('SELECT id FROM notes WHERE client_request_id = ?').bind(requestId).first<{ id: string }>();
    if (first) return { note: await getNote(env, first.id), created: false };
  }
  return { note: await getNote(env, id), created: true };
}

export async function getNote(env: Env, id: string) {
  const row = await env.DB.prepare('SELECT * FROM notes WHERE id = ? AND deleted_at IS NULL').bind(id).first<NoteRow>();
  if (!row) throw new HttpError(404, 'Note not found');
  return noteOut(row);
}

export async function listNotes(env: Env, onlyUnhandled = false, limit = 50) {
  const { results } = await env.DB.prepare(
    'SELECT * FROM notes WHERE deleted_at IS NULL AND (? = 0 OR handled_at IS NULL) ORDER BY created_at DESC LIMIT ?',
  )
    .bind(onlyUnhandled ? 1 : 0, limit)
    .all<NoteRow>();
  return results.map(noteOut);
}

export async function setNoteHandled(env: Env, id: string, handled: boolean) {
  await getNote(env, id);
  await env.DB.prepare('UPDATE notes SET handled_at = ? WHERE id = ?').bind(handled ? Date.now() : null, id).run();
  return getNote(env, id);
}

export async function deleteNote(env: Env, id: string) {
  const note = await getNote(env, id);
  await env.DB.prepare('UPDATE notes SET deleted_at = ? WHERE id = ?').bind(Date.now(), id).run();
  return note;
}

// ---- One-tap actions ("Get me home") --------------------------------------------

/** ride_home: get me home. ride_to: a ride to `destination`. running_late: tell whoever's waiting (the note says what and by how much). */
export const ACTION_TYPES = ['ride_home', 'ride_to', 'running_late'] as const;
export const ACTION_STATUSES = ['pending', 'acknowledged', 'in_progress', 'waiting', 'done', 'cancelled', 'failed'] as const;
const OPEN_STATUSES = ['pending', 'acknowledged', 'in_progress', 'waiting'];
const OPEN_SQL = "('pending', 'acknowledged', 'in_progress', 'waiting')";

interface ActionRow {
  id: string;
  type: string;
  status: string;
  note: string | null;
  created_at: number;
  updated_at: number;
  pickup_lat: number | null;
  pickup_lon: number | null;
  pickup_accuracy_m: number | null;
  destination: string | null;
  client_request_id: string | null;
  error_detail: string | null;
  agent_seen_at: number | null;
  project_id: string | null;
}

export interface Pickup {
  lat: number;
  lon: number;
  accuracy_m: number | null;
}

const actionOut = (r: ActionRow) => ({
  id: r.id,
  type: r.type,
  status: r.status,
  open: OPEN_STATUSES.includes(r.status),
  note: r.note,
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
  /** New (additive): where you are, only if you chose to share it with this request. */
  pickup: r.pickup_lat !== null && r.pickup_lon !== null ? { lat: r.pickup_lat, lon: r.pickup_lon, accuracy_m: r.pickup_accuracy_m } : null,
  /** New (additive): your saved home, e.g. {"label": "...", "lat": .., "lon": ..}. */
  destination: r.destination ? (JSON.parse(r.destination) as Home) : null,
  /** New (v5): the id the phone sent, so a retry returns this request instead of making another. */
  request_id: r.client_request_id,
  /** New (v5): why it failed, when it did. */
  error: r.error_detail,
  /** New (v5): when the agent first picked it up (null = still queued). */
  agent_seen_at: iso(r.agent_seen_at),
  project_id: r.project_id,
});
export type Action = ReturnType<typeof actionOut>;

export async function getAction(env: Env, id: string): Promise<Action> {
  const row = await env.DB.prepare('SELECT * FROM actions WHERE id = ?').bind(id).first<ActionRow>();
  if (!row) throw new HttpError(404, 'Action not found');
  return actionOut(row);
}

/**
 * A second tap within 15 minutes returns the open request instead of making a duplicate. "The same request"
 * means the same type, and for a ride somewhere the same place, and for running late the same note
 * (running late to two different things is two requests).
 */
export async function createAction(
  env: Env, type: string, deviceId: string, note: string | null, pickup: Pickup | null = null, destination: Home | null = null, requestId: string | null = null,
): Promise<{ action: Action; created: boolean }> {
  const now = Date.now();
  if (requestId) {
    const same = await env.DB.prepare('SELECT * FROM actions WHERE client_request_id = ?').bind(requestId).first<ActionRow>();
    if (same) return { action: actionOut(same), created: false };
  }
  const home = type === 'ride_home' ? await getHome(env) : destination;
  const destJson = home ? JSON.stringify(home) : null;
  const sameSql = type === 'ride_to' ? ' AND destination IS ?' : type === 'running_late' ? ' AND note IS ?' : '';
  const sameArgs = type === 'ride_to' ? [destJson] : type === 'running_late' ? [note] : [];
  const openSql = `SELECT * FROM actions WHERE type = ? AND status IN ${OPEN_SQL} AND created_at > ?${sameSql}
     ORDER BY created_at DESC LIMIT 1`;
  const open = await env.DB.prepare(openSql).bind(type, now - 15 * 60_000, ...sameArgs).first<ActionRow>();
  if (open) {
    // A second tap can still add your location if the first one didn't have it.
    if (pickup && open.pickup_lat === null) {
      await env.DB.prepare('UPDATE actions SET pickup_lat = ?, pickup_lon = ?, pickup_accuracy_m = ?, updated_at = ? WHERE id = ?')
        .bind(pickup.lat, pickup.lon, pickup.accuracy_m, now, open.id)
        .run();
      return { action: await getAction(env, open.id), created: false };
    }
    return { action: actionOut(open), created: false };
  }
  const id = newId('act');
  // Inserted only if none is open. Two taps at the same moment can't both get in: the check and the insert are one statement.
  const res = await env.DB.prepare(
    `INSERT INTO actions (id, type, status, note, device_id, created_at, updated_at, pickup_lat, pickup_lon, pickup_accuracy_m, destination, client_request_id)
     SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
     WHERE NOT EXISTS (SELECT 1 FROM actions WHERE type = ? AND status IN ${OPEN_SQL} AND created_at > ?${sameSql})`,
  )
    .bind(id, type, 'pending', note, deviceId, now, now, pickup?.lat ?? null, pickup?.lon ?? null, pickup?.accuracy_m ?? null, destJson, requestId, type, now - 15 * 60_000, ...sameArgs)
    .run();
  if (!res.meta.changes) {
    const existing = await env.DB.prepare(openSql).bind(type, now - 15 * 60_000, ...sameArgs).first<ActionRow>();
    if (existing) return { action: actionOut(existing), created: false };
    throw new HttpError(409, 'Please try again');
  }
  return { action: await getAction(env, id), created: true };
}

/** A new ride replaces any other ride still open (you can only take one): returns the ones it cancelled. */
export async function supersedeRides(env: Env, keepId: string): Promise<Action[]> {
  const { results } = await env.DB.prepare(
    `UPDATE actions SET status = 'cancelled', updated_at = ?
     WHERE id != ? AND type IN ('ride_home', 'ride_to') AND status IN ${OPEN_SQL} RETURNING *`,
  ).bind(Date.now(), keepId).all<ActionRow>();
  return results.map(actionOut);
}

export async function listActions(env: Env, filter: 'open' | 'all' | (typeof ACTION_STATUSES)[number] = 'all', limit = 20): Promise<Action[]> {
  const statuses = filter === 'open' ? OPEN_STATUSES : filter === 'all' ? [...ACTION_STATUSES] : [filter];
  const { results } = await env.DB.prepare(
    `SELECT * FROM actions WHERE status IN (${statuses.map(() => '?').join(', ')}) ORDER BY created_at DESC LIMIT ?`,
  )
    .bind(...statuses, limit)
    .all<ActionRow>();
  return results.map(actionOut);
}

export async function updateAction(
  env: Env, id: string, status: string | null, note: string | null | undefined, onlyIfOpen = false, error: string | null = null,
): Promise<Action> {
  const current = await getAction(env, id);
  if (onlyIfOpen && !current.open) throw new HttpError(409, `This request is already ${current.status.replace('_', ' ')}`);
  const sets = ['updated_at = ?'];
  const vals: unknown[] = [Date.now()];
  if (status) sets.push('status = ?'), vals.push(status);
  if (note !== undefined) sets.push('note = ?'), vals.push(note);
  if (status === 'failed' || error) sets.push('error_detail = ?'), vals.push(error);
  else if (status) sets.push('error_detail = NULL');
  await env.DB.prepare(`UPDATE actions SET ${sets.join(', ')} WHERE id = ?`).bind(...vals, id).run();
  return getAction(env, id);
}

// ---- Agent status strip ------------------------------------------------------------

export const AGENT_STATES = ['idle', 'working', 'waiting', 'done', 'error'] as const;
const STALE_MS = 10 * 60_000;

interface ActivityRow {
  id: string;
  state: string;
  label: string;
  detail: string | null;
  updated_at: number;
}

const activityOut = (r: ActivityRow, now = Date.now()) => ({
  state: r.state,
  label: r.label,
  detail: r.detail,
  updated_at: iso(r.updated_at),
  stale: now - r.updated_at > STALE_MS,
});

/** Labels are plain one-line text (they can appear on the lock screen), ~60 chars max. */
/** Each agent keeps its own status; `agentId` null is the personal agent, the one the apps show. */
export async function putAgentStatus(env: Env, b: Body, agentId: string | null = null) {
  const state = oneOf(b.state, 'state', AGENT_STATES, 'working');
  const label = plain(b.label, 'label', 60);
  if (!label) throw new HttpError(400, 'label is required');
  const detail = plain(b.detail, 'detail', 140);
  const now = Date.now();
  const at = time(b.updated_at, 'updated_at', tzOf(env)) ?? now;
  if (at > now + 5 * 60_000) throw new HttpError(400, 'updated_at is in the future');
  await env.DB.batch([
    env.DB.prepare('INSERT INTO agent_activity (id, state, label, detail, updated_at, agent_id) VALUES (?, ?, ?, ?, ?, ?)').bind(newId('st'), state, label, detail, at, agentId),
    env.DB.prepare('DELETE FROM agent_activity WHERE agent_id IS ? AND id NOT IN (SELECT id FROM agent_activity WHERE agent_id IS ? ORDER BY updated_at DESC, rowid DESC LIMIT 50)').bind(agentId, agentId),
  ]);
  return getAgentStatus(env, 10, agentId);
}

export async function getAgentStatus(env: Env, recent = 10, agentId: string | null = null) {
  const { results } = await env.DB.prepare('SELECT * FROM agent_activity WHERE agent_id IS ? ORDER BY updated_at DESC, rowid DESC LIMIT ?').bind(agentId, recent).all<ActivityRow>();
  const now = Date.now();
  return { current: results[0] ? activityOut(results[0], now) : null, recent: results.map((r) => activityOut(r, now)) };
}

// ---- Live Activities (the agent's own cards on the Lock Screen / Dynamic Island) ---------

export const LIVE_STYLES = ['countdown', 'timer', 'progress', 'status'] as const;
export const LIVE_COLORS = ['red', 'orange', 'yellow', 'green', 'mint', 'teal', 'cyan', 'blue', 'indigo', 'purple', 'pink', 'brown', 'gray'] as const;
type LiveStyle = (typeof LIVE_STYLES)[number];
export { LIVE_LAYOUTS };
const MAX_ACTIVE_LIVE = 5;
/** iOS keeps a Live Activity for about 8 hours, so none of ours may run longer. */
const LIVE_MAX_MS = 8 * 3600_000;
const MIN = 60_000;

interface LiveActivityRow {
  id: string;
  key: string | null;
  title: string;
  subtitle: string | null;
  style: LiveStyle;
  target_at: number | null;
  started_at: number | null;
  progress: number | null;
  status: string | null;
  note: string | null;
  symbol: string | null;
  color: string | null;
  url: string | null;
  layout: LiveLayout | null;
  preset: string | null;
  value_text: string | null;
  from_label: string | null;
  to_label: string | null;
  step: number | null;
  steps: number | null;
  step_names: string | null;
  metrics: string | null;
  look: string | null;
  source: 'agent' | 'user';
  state: 'active' | 'ended' | 'dismissed';
  end_at: number | null;
  dismiss_in_minutes: number;
  shown_at: number | null;
  created_at: number;
  updated_at: number;
  ended_at: number | null;
}

const liveActivityOut = (r: LiveActivityRow) => ({
  id: r.id,
  key: r.key,
  title: r.title,
  subtitle: r.subtitle,
  style: r.style,
  target_at: iso(r.target_at),
  started_at: iso(r.started_at),
  progress: r.progress,
  status: r.status,
  note: r.note,
  symbol: r.symbol,
  color: r.color,
  url: r.url,
  /** New (additive): how the card is laid out, and the extra fields that layout uses. */
  layout: (r.layout ?? 'standard') as LiveLayout,
  preset: r.preset,
  value_text: r.value_text,
  from_label: r.from_label,
  to_label: r.to_label,
  step: r.step,
  steps: r.steps,
  /** The stage names, when steps was sent as a list (steps is then their count). */
  step_names: r.step_names ? (JSON.parse(r.step_names) as string[]) : [],
  metrics: r.metrics ? (JSON.parse(r.metrics) as { label: string; value: string }[]) : [],
  /** New (additive): how the card looks. null = the user's default look (paper, unless they changed it). */
  look: r.look ? (JSON.parse(r.look) as Record<string, string | boolean>) : null,
  /** agent: you posted it. user: the user built it in the app. */
  source: r.source ?? 'agent',
  state: r.state,
  end_at: iso(r.end_at),
  dismiss_in_minutes: r.dismiss_in_minutes,
  shown_at: iso(r.shown_at),
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
  ended_at: iso(r.ended_at),
});
export type LiveActivity = ReturnType<typeof liveActivityOut>;

/** What the agent can set (everything except key and state). */
type LiveFields = Pick<
  LiveActivityRow,
  'title' | 'subtitle' | 'style' | 'target_at' | 'started_at' | 'progress' | 'status' | 'note' | 'symbol' | 'color' | 'url' | 'end_at' | 'dismiss_in_minutes'
  | 'layout' | 'value_text' | 'from_label' | 'to_label' | 'step' | 'steps' | 'step_names' | 'metrics' | 'look'
>;
type LivePatch = Partial<LiveFields>;

const LOOK_CHOICES = {
  surface: ['paper', 'cream', 'charcoal', 'white', 'black', 'deep', 'bright', 'glass', 'custom'],
  pattern: ['ruled', 'grid', 'dots', 'plain'],
  font: ['serif', 'system', 'rounded', 'mono'],
  density: ['compact', 'regular', 'roomy'],
  icon: ['badge', 'plain', 'none'],
  value_size: ['small', 'regular', 'large'],
  bar: ['thin', 'regular', 'thick'],
  island_left: ['icon', 'value', 'progress', 'none'],
  island_right: ['value', 'icon', 'progress', 'none'],
  island_color: ['tint', 'white'],
} as const;
const LOOK_SWITCHES = ['margin', 'wash', 'border'] as const;
const LOOK_COLORS = ['surface_hex', 'ink_hex'] as const;

/** Checks a look: unknown keys and values are refused, so a typo is a clear 400 rather than a card that ignores it. */
function liveLook(v: unknown): string | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'object' || Array.isArray(v)) throw new HttpError(400, 'look must be an object, like {"surface":"cream","pattern":"grid"}');
  const out: Record<string, string | boolean> = {};
  for (const [k, val] of Object.entries(v as Body)) {
    if (val === null) continue;
    if (k in LOOK_CHOICES) {
      const options = LOOK_CHOICES[k as keyof typeof LOOK_CHOICES] as readonly string[];
      if (typeof val !== 'string' || !options.includes(val)) throw new HttpError(400, `look.${k} must be one of: ${options.join(', ')}`);
      out[k] = val;
    } else if ((LOOK_SWITCHES as readonly string[]).includes(k)) {
      if (typeof val !== 'boolean') throw new HttpError(400, `look.${k} must be true or false`);
      out[k] = val;
    } else if ((LOOK_COLORS as readonly string[]).includes(k)) {
      if (typeof val !== 'string' || !/^#[0-9A-Fa-f]{6}$/.test(val)) throw new HttpError(400, `look.${k} must be a colour like #1F6FEB`);
      out[k] = val;
    } else {
      throw new HttpError(400, `look has no option called ${k}`);
    }
  }
  if (out.surface === 'custom' && !out.surface_hex) throw new HttpError(400, 'look.surface "custom" needs look.surface_hex');
  return Object.keys(out).length ? JSON.stringify(out) : null;
}

function liveProgress(v: unknown): number | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'number' || !Number.isFinite(v) || v < 0 || v > 1) throw new HttpError(400, 'progress must be a number from 0 to 1, like 0.4 for 40%');
  return v;
}

function liveInt(v: unknown, field: string, min: number, max: number): number | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'number' || !Number.isInteger(v) || v < min || v > max) throw new HttpError(400, `${field} must be a whole number from ${min} to ${max}`);
  return v;
}

/** Up to 3 small label/value tiles. Returns the JSON to store, or null for none. */
function liveMetrics(v: unknown): string | null {
  if (v === undefined || v === null) return null;
  if (!Array.isArray(v) || v.length > 3) throw new HttpError(400, 'metrics must be an array of up to 3 {label, value} objects');
  const out = v.map((m, i) => {
    if (typeof m !== 'object' || m === null) throw new HttpError(400, `metrics[${i}] must be {label, value}`);
    const label = plain((m as Body).label, `metrics[${i}].label`, 12);
    const value = plain((m as Body).value, `metrics[${i}].value`, 16);
    if (!label || !value) throw new HttpError(400, `metrics[${i}] needs a label (up to 12 characters) and a value (up to 16)`);
    return { label, value };
  });
  return out.length ? JSON.stringify(out) : null;
}

function liveDismissMinutes(v: unknown): number {
  if (v === undefined || v === null) return 0;
  if (typeof v !== 'number' || !Number.isInteger(v) || v < 0 || v > 240) throw new HttpError(400, 'dismiss_in_minutes must be a whole number from 0 to 240');
  return v;
}

function liveColor(v: unknown): string | null {
  const c = str(v, 'color', 20);
  if (!c) return null;
  if (/^#[0-9a-f]{6}$/i.test(c)) return c.toUpperCase();
  const name = c.toLowerCase();
  if ((LIVE_COLORS as readonly string[]).includes(name)) return name;
  throw new HttpError(400, `color must be #RRGGBB or one of: ${LIVE_COLORS.join(', ')}`);
}

/**
 * Checks each field on its own. Only keys present in the body are returned, so PATCH can tell "absent" from "clear".
 * Times sent back unchanged (e.g. a countdown that already reached zero) skip the time-window checks.
 */
function parseLivePatch(b: Body, tz: string, now: number, cur: LiveActivityRow | null = null): LivePatch {
  const p: LivePatch = {};
  if ('title' in b) {
    const title = plain(b.title, 'title', 60);
    if (!title) throw new HttpError(400, 'title is required');
    p.title = title;
  }
  if ('subtitle' in b) p.subtitle = plain(b.subtitle, 'subtitle', 80);
  if ('status' in b) p.status = plain(b.status, 'status', 40);
  if ('note' in b) p.note = plain(b.note, 'note', 140);
  // "style": null means "work it out from the other fields" (or keep it, on PATCH).
  if ('style' in b && b.style !== null) p.style = oneOf(b.style, 'style', LIVE_STYLES, 'status');
  if ('target_at' in b) {
    const t = time(b.target_at, 'target_at', tz);
    const changed = t !== null && t !== cur?.target_at;
    if (changed && t <= now - MIN) throw new HttpError(400, 'target_at is in the past. Send a time within the next 8 hours.');
    const cap = (cur?.created_at ?? now) + LIVE_MAX_MS;
    if (changed && t > cap) {
      throw new HttpError(400, cur
        ? `target_at is after this Live Activity has to end (${new Date(cap).toISOString()}); iOS removes it 8 hours after it started. End this one and post a new one for the new time.`
        : 'target_at must be within the next 8 hours (iOS keeps a Live Activity for about 8 hours at most). Post it closer to the time.');
    }
    p.target_at = t;
  }
  if ('started_at' in b) {
    const t = time(b.started_at, 'started_at', tz);
    if (t !== null && t !== cur?.started_at && (t > now + MIN || t < now - LIVE_MAX_MS)) {
      throw new HttpError(400, 'started_at must be within the last 8 hours, and not in the future');
    }
    p.started_at = t;
  }
  if ('progress' in b) p.progress = liveProgress(b.progress);
  if ('layout' in b) p.layout = b.layout === null ? null : oneOf(b.layout, 'layout', LIVE_LAYOUTS, 'standard');
  if ('value_text' in b) p.value_text = plain(b.value_text, 'value_text', 24);
  if ('from_label' in b) p.from_label = plain(b.from_label, 'from_label', 24);
  if ('to_label' in b) p.to_label = plain(b.to_label, 'to_label', 24);
  if ('steps' in b) {
    if (Array.isArray(b.steps)) {
      // A list of stage names: steps becomes how many there are.
      if (b.steps.length < 2 || b.steps.length > 8) throw new HttpError(400, 'steps as a list needs 2 to 8 stage names');
      const names = b.steps.map((n, i) => plain(n, `steps[${i}]`, 24));
      if (names.some((n) => !n)) throw new HttpError(400, 'stage names can\'t be empty (24 characters at most each)');
      p.step_names = JSON.stringify(names);
      p.steps = names.length;
    } else {
      p.steps = liveInt(b.steps, 'steps', 2, 8);
    }
  }
  if ('step' in b) p.step = liveInt(b.step, 'step', 1, 8);
  if ('metrics' in b) p.metrics = liveMetrics(b.metrics);
  if ('look' in b) p.look = liveLook(b.look);
  if ('symbol' in b) {
    const s = str(b.symbol, 'symbol', 60);
    if (s && !/^[a-z0-9]+(\.[a-z0-9]+)*$/.test(s)) throw new HttpError(400, 'symbol must be an SF Symbol name like car.fill or fork.knife');
    p.symbol = s;
  }
  if ('color' in b) p.color = liveColor(b.color);
  if ('url' in b) p.url = httpsUrl(b.url, 'url');
  if ('end_at' in b) {
    const t = time(b.end_at, 'end_at', tz);
    if (t !== null && t <= now) throw new HttpError(400, 'end_at must be in the future');
    p.end_at = t;
  }
  if ('dismiss_in_minutes' in b) p.dismiss_in_minutes = liveDismissMinutes(b.dismiss_in_minutes);
  return p;
}

/** Merges a patch onto the current row (or onto nothing, for a new one) and checks the result as a whole. */
function resolveLive(cur: LiveActivityRow | null, p: LivePatch, now: number): LiveFields {
  const cap = (cur?.created_at ?? now) + LIVE_MAX_MS;
  const pick = <K extends keyof LiveFields>(k: K): LiveFields[K] | null => (k in p ? (p[k] ?? null) : (cur?.[k] ?? null));
  const title = pick('title');
  if (!title) throw new HttpError(400, 'title is required');
  const target_at = pick('target_at');
  const progress = pick('progress');
  let started_at = pick('started_at');
  // A new one without a style gets one from its fields; an existing one keeps its style unless told otherwise.
  const style: LiveStyle =
    p.style ?? cur?.style ?? (target_at !== null ? 'countdown' : progress !== null ? 'progress' : started_at !== null ? 'timer' : 'status');
  if (style === 'countdown' && target_at === null) throw new HttpError(400, 'A countdown needs target_at (the time it counts down to)');
  if (style === 'progress' && progress === null) throw new HttpError(400, 'A progress Live Activity needs progress (a number from 0 to 1)');
  if (style === 'timer' && started_at === null) started_at = now;

  const layout = (pick('layout') ?? 'standard') as LiveLayout;
  const step = pick('step');
  const steps = pick('steps');
  const metrics = pick('metrics');
  if (step !== null && steps !== null && step > steps) throw new HttpError(400, 'step can\'t be more than steps');
  const stepNames = pick('step_names');
  if (stepNames && steps !== null && (JSON.parse(stepNames) as string[]).length !== steps) {
    throw new HttpError(400, 'steps must match the number of stage names. Send steps as the new list of names.');
  }
  if (layout === 'journey' && progress === null && target_at === null) throw new HttpError(400, 'A journey layout needs progress or target_at (something to move the dot along)');
  if (layout === 'steps' && (steps === null || step === null)) throw new HttpError(400, 'A steps layout needs steps (2–8) and step (the current one)');
  if (layout === 'ring' && progress === null) throw new HttpError(400, 'A ring layout needs progress (a number from 0 to 1)');
  if (layout === 'stats' && !metrics) throw new HttpError(400, 'A stats layout needs metrics (1–3 {label, value} tiles)');

  // Default end: 15 minutes after a countdown reaches zero, otherwise as late as iOS allows.
  const defaultEnd = (s: LiveStyle, target: number | null) => {
    if (s !== 'countdown' || target === null) return cap;
    const end = Math.min(cap, target + 15 * MIN);
    return end > now ? end : Math.min(cap, now + 15 * MIN);
  };
  let end_at: number;
  const endSent = p.end_at != null && p.end_at !== cur?.end_at; // an unchanged end_at sent back is not a new choice
  if (endSent) {
    if (p.end_at! > cap) {
      throw new HttpError(400, `end_at can be at most 8 hours after the Live Activity was created (${new Date(cap).toISOString()}); iOS removes it after that`);
    }
    end_at = p.end_at!;
  } else if (cur?.end_at != null && p.end_at !== null && cur.end_at !== defaultEnd(cur.style, cur.target_at)) {
    end_at = cur.end_at; // chosen on purpose earlier: keep it
  } else {
    end_at = defaultEnd(style, target_at);
  }
  return {
    title,
    subtitle: pick('subtitle'),
    style,
    target_at,
    started_at,
    progress,
    status: pick('status'),
    note: pick('note'),
    symbol: pick('symbol'),
    color: pick('color'),
    url: pick('url'),
    end_at,
    dismiss_in_minutes: p.dismiss_in_minutes ?? cur?.dismiss_in_minutes ?? 0,
    layout: layout === 'standard' ? null : layout,
    value_text: pick('value_text'),
    from_label: pick('from_label'),
    to_label: pick('to_label'),
    step,
    steps,
    step_names: pick('step_names'),
    metrics,
    look: pick('look'),
  };
}

/** Running ones whose end time has passed are marked ended (as of that time). */
const EXPIRE_LIVE_SQL =
  "UPDATE live_activities SET state = 'ended', ended_at = end_at, updated_at = MAX(updated_at, end_at) WHERE state = 'active' AND end_at <= ?";

/** Called before every read or change, so nothing past its end time is ever shown or edited. */
async function expireLiveActivities(env: Env, now: number): Promise<void> {
  await env.DB.prepare(EXPIRE_LIVE_SQL).bind(now).run();
}

async function getLiveRow(env: Env, id: string): Promise<LiveActivityRow> {
  const row = await env.DB.prepare('SELECT * FROM live_activities WHERE id = ?').bind(id).first<LiveActivityRow>();
  if (!row) throw new HttpError(404, 'Live Activity not found');
  return row;
}

const notActive = (r: LiveActivityRow) =>
  new HttpError(
    409,
    r.state === 'dismissed'
      ? 'The user removed this Live Activity. Post a new one only if something new happens.'
      : 'This Live Activity has already ended. Post a new one instead.',
  );

export async function getLiveActivity(env: Env, id: string): Promise<LiveActivity> {
  await expireLiveActivities(env, Date.now());
  return liveActivityOut(await getLiveRow(env, id));
}

/**
 * "active": running now. "all": the newest 50 of any state.
 * "device": running ones plus ones that ended in the last 30 minutes, plus ones still within their dismiss_in_minutes
 * linger (at least 30 minutes), so the phone can show their final state and take them down too.
 */
export async function listLiveActivities(env: Env, which: 'active' | 'all' | 'device' = 'active'): Promise<LiveActivity[]> {
  const now = Date.now();
  await expireLiveActivities(env, now);
  const query =
    which === 'active' ? env.DB.prepare("SELECT * FROM live_activities WHERE state = 'active' ORDER BY created_at DESC, rowid DESC")
    : which === 'all' ? env.DB.prepare('SELECT * FROM live_activities ORDER BY created_at DESC, rowid DESC LIMIT 50')
    : env.DB.prepare(
        `SELECT * FROM live_activities WHERE state = 'active' OR ended_at >= ? OR (state = 'ended' AND ended_at + dismiss_in_minutes * 60000 >= ?)
         ORDER BY state = 'active' DESC, created_at DESC, rowid DESC LIMIT 20`,
      ).bind(now - 30 * MIN, now);
  const { results } = await query.all<LiveActivityRow>();
  return results.map(liveActivityOut);
}

async function applyLivePatch(env: Env, cur: LiveActivityRow, p: LivePatch, now: number): Promise<LiveActivity> {
  const f = resolveLive(cur, p, now);
  const row = await env.DB.prepare(
    `UPDATE live_activities SET title = ?, subtitle = ?, style = ?, target_at = ?, started_at = ?, progress = ?, status = ?, note = ?,
       symbol = ?, color = ?, url = ?, end_at = ?, dismiss_in_minutes = ?, layout = ?, value_text = ?, from_label = ?, to_label = ?,
       step = ?, steps = ?, step_names = ?, metrics = ?, look = ?, updated_at = MAX(updated_at, ?)
     WHERE id = ? AND state = 'active' RETURNING *`,
  )
    .bind(f.title, f.subtitle, f.style, f.target_at, f.started_at, f.progress, f.status, f.note, f.symbol, f.color, f.url, f.end_at, f.dismiss_in_minutes,
      f.layout, f.value_text, f.from_label, f.to_label, f.step, f.steps, f.step_names, f.metrics, f.look, now, cur.id)
    .first<LiveActivityRow>();
  if (!row) throw notActive(await getLiveRow(env, cur.id));
  return liveActivityOut(row);
}

/** `duration_minutes` is a relative end for a countdown: it becomes target_at (unless one was sent). Ignored for other styles. */
function withDuration(b: Body, now: number): Body {
  if (!('duration_minutes' in b) || b.duration_minutes === null) return b;
  const d = liveInt(b.duration_minutes, 'duration_minutes', 1, 480);
  const countdown = b.style === undefined || b.style === null || b.style === 'countdown';
  if (d === null || !countdown || (b.target_at !== undefined && b.target_at !== null)) return b;
  return { ...b, target_at: new Date(now + d * MIN).toISOString() };
}

const PRESET_FIELD_KEYS = [
  'layout', 'style', 'symbol', 'color', 'subtitle', 'status', 'note', 'from_label', 'to_label', 'step', 'steps', 'metrics',
  'progress', 'duration_minutes', 'dismiss_in_minutes', 'look',
] as const;

/** Checks the fields of a preset being saved (no times: a preset is a look, not a moment) and returns just the allowed ones. */
export function cleanPresetFields(env: Env, input: Body): Body {
  const sub: Body = {};
  for (const k of PRESET_FIELD_KEYS) if (k in input && input[k] !== undefined) sub[k] = input[k];
  parseLivePatch(sub, tzOf(env), Date.now()); // throws a clear 400 for anything invalid
  if ('duration_minutes' in sub) liveInt(sub.duration_minutes, 'duration_minutes', 1, 480);
  return sub;
}

/**
 * Starts a Live Activity. A `preset` supplies defaults (anything you send replaces them: that's how you remix one).
 * When `key` matches a running one, that one is updated instead (fields given replace, the rest are kept). At most 5 run at once.
 */
export async function createLiveActivity(env: Env, input: Body, source: 'agent' | 'user' = 'agent'): Promise<{ live_activity: LiveActivity; updated: boolean }> {
  const now = Date.now();
  const key = str(input.key, 'key', 64);
  if (key && !/^[A-Za-z0-9._:-]+$/.test(key)) throw new HttpError(400, 'key can only use letters, digits and . _ : -');
  const tz = tzOf(env);
  await expireLiveActivities(env, now);
  const runningWithKey = () =>
    key ? env.DB.prepare("SELECT * FROM live_activities WHERE key = ? AND state = 'active'").bind(key).first<LiveActivityRow>() : null;

  // Updating a running one only takes what was sent (preset defaults must not reset what it already shows).
  const sent = withDuration(input, now);
  const existing = await runningWithKey();
  if (existing) return { live_activity: await applyLivePatch(env, existing, parseLivePatch(sent, tz, now, existing), now), updated: true };
  if (key && input.revive !== true) {
    const last = await env.DB.prepare(
      'SELECT * FROM live_activities WHERE key = ? ORDER BY created_at DESC, rowid DESC LIMIT 1',
    ).bind(key).first<LiveActivityRow>();
    // The user removed it while it would still be running: a keyed "update" must not put it back.
    if (last?.state === 'dismissed' && last.end_at !== null && last.end_at > now) throw notActive(last);
  }

  let b = input;
  let presetName: string | null = null;
  if ('preset' in input && input.preset !== null && input.preset !== undefined) {
    presetName = str(input.preset, 'preset', 32);
    const preset = presetName ? await findPreset(env, presetName) : null;
    if (!preset) throw new HttpError(400, `Unknown preset "${presetName}". GET /agent/live-activity-presets lists the available ones.`);
    b = { ...preset.fields, ...input };
  }
  b = withDuration(b, now);

  const p = parseLivePatch(b, tz, now);
  const f = resolveLive(null, p, now);
  const id = newId('la');
  // One statement checks the limit and inserts, so two posts at the same moment can't both squeeze in.
  const res = await env.DB.prepare(
    `INSERT INTO live_activities (id, key, title, subtitle, style, target_at, started_at, progress, status, note, symbol, color, url,
       state, end_at, dismiss_in_minutes, created_at, updated_at, layout, preset, value_text, from_label, to_label, step, steps, step_names, metrics, look, source)
     SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'active', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
     WHERE (SELECT COUNT(*) FROM live_activities WHERE state = 'active') < ?
     ON CONFLICT DO NOTHING`,
  )
    .bind(id, key, f.title, f.subtitle, f.style, f.target_at, f.started_at, f.progress, f.status, f.note, f.symbol, f.color, f.url,
      f.end_at, f.dismiss_in_minutes, now, now, f.layout, presetName, f.value_text, f.from_label, f.to_label, f.step, f.steps, f.step_names, f.metrics, f.look, source,
      MAX_ACTIVE_LIVE)
    .run();
  if (res.meta.changes) return { live_activity: liveActivityOut(await getLiveRow(env, id)), updated: false };
  // Another post with the same key got in first: update that one.
  const raced = await runningWithKey();
  if (raced) return { live_activity: await applyLivePatch(env, raced, parseLivePatch(sent, tz, now, raced), now), updated: true };
  throw new HttpError(409, `Too many Live Activities (max ${MAX_ACTIVE_LIVE} active). End one first.`);
}

/** Partial update of a running Live Activity. The combined result is checked again (a countdown still needs target_at). */
export async function updateLiveActivity(env: Env, id: string, b: Body): Promise<LiveActivity> {
  const now = Date.now();
  await expireLiveActivities(env, now);
  const cur = await getLiveRow(env, id);
  if (cur.state !== 'active') throw notActive(cur);
  if ('key' in b && str(b.key, 'key', 64) !== cur.key) throw new HttpError(400, "key can't be changed. Post a new Live Activity with the new key instead.");
  if ('state' in b && b.state !== cur.state) throw new HttpError(400, 'To end a Live Activity, POST /agent/live-activities/{id}/end');
  return applyLivePatch(env, cur, parseLivePatch(withDuration(b, now), tzOf(env), now, cur), now);
}

/** Ends it now, optionally with a final status, note or progress. Ending one that already ended changes nothing. */
export async function endLiveActivity(env: Env, id: string, b: Body): Promise<LiveActivity> {
  const now = Date.now();
  const sets = ["state = 'ended'", 'ended_at = ?', 'updated_at = ?'];
  const vals: unknown[] = [now, now];
  if ('status' in b) sets.push('status = ?'), vals.push(plain(b.status, 'status', 40));
  if ('note' in b) sets.push('note = ?'), vals.push(plain(b.note, 'note', 140));
  if ('progress' in b && b.progress !== null) sets.push('progress = ?'), vals.push(liveProgress(b.progress));
  if ('dismiss_in_minutes' in b) sets.push('dismiss_in_minutes = ?'), vals.push(liveDismissMinutes(b.dismiss_in_minutes));
  await expireLiveActivities(env, now);
  const row = await env.DB.prepare(`UPDATE live_activities SET ${sets.join(', ')} WHERE id = ? AND state = 'active' RETURNING *`)
    .bind(...vals, id)
    .first<LiveActivityRow>();
  return liveActivityOut(row ?? (await getLiveRow(env, id)));
}

/** The phone put it on screen. `first` is true only the first time. */
export async function markLiveActivityShown(env: Env, id: string): Promise<{ live_activity: LiveActivity; first: boolean }> {
  const now = Date.now();
  await expireLiveActivities(env, now);
  const row = await env.DB.prepare('UPDATE live_activities SET shown_at = ? WHERE id = ? AND shown_at IS NULL RETURNING *').bind(now, id).first<LiveActivityRow>();
  if (row) return { live_activity: liveActivityOut(row), first: true };
  return { live_activity: liveActivityOut(await getLiveRow(env, id)), first: false };
}

/** The user removed it on the phone. `changed` is false when it had already ended or been removed. */
export async function dismissLiveActivity(env: Env, id: string): Promise<{ live_activity: LiveActivity; changed: boolean }> {
  const now = Date.now();
  await expireLiveActivities(env, now);
  const row = await env.DB.prepare(
    "UPDATE live_activities SET state = 'dismissed', ended_at = ?, updated_at = ? WHERE id = ? AND state = 'active' RETURNING *",
  )
    .bind(now, now, id)
    .first<LiveActivityRow>();
  if (row) return { live_activity: liveActivityOut(row), changed: true };
  return { live_activity: liveActivityOut(await getLiveRow(env, id)), changed: false };
}

// ---- Watch glance ------------------------------------------------------------------

/** Everything a watch face needs in one small response. */
// ---- App look (so the watch can follow the accent colour picked on the phone) ----------

export const THEME_ACCENTS = ['red', 'clay', 'orange', 'pink', 'purple', 'indigo', 'blue', 'teal', 'green', 'graphite', 'custom'] as const;

export interface AppTheme {
  accent: string;
  /** "RRGGBB", used when accent is "custom". */
  custom: string | null;
}

export async function getTheme(env: Env): Promise<AppTheme | null> {
  const raw = await getSetting(env, 'theme');
  if (!raw) return null;
  try {
    return JSON.parse(raw) as AppTheme;
  } catch {
    return null;
  }
}

export async function putTheme(env: Env, b: Body): Promise<AppTheme> {
  const accent = oneOf(b.accent, 'accent', THEME_ACCENTS, 'red');
  const custom = str(b.custom, 'custom', 7)?.replace(/^#/, '') ?? null;
  if (custom !== null && !/^[0-9a-fA-F]{6}$/.test(custom)) throw new HttpError(400, 'custom must be a colour like E72E3C');
  const theme: AppTheme = { accent, custom: custom ? custom.toUpperCase() : null };
  await putSetting(env, 'theme', JSON.stringify(theme));
  return theme;
}

export async function getGlance(env: Env) {
  const now = Date.now();
  const tz = tzOf(env);
  const today = new Intl.DateTimeFormat('en-CA', { timeZone: tz }).format(new Date(now));
  const [todos, yesterday, day, tomorrow, actions, status, updates, counts, live] = await Promise.all([
    listTodos(env, false),
    getDay(env, addDays(today, -1)),
    getDay(env, today),
    getDay(env, addDays(today, 1)),
    listActions(env, 'all', 3),
    getAgentStatus(env, 1),
    listUpdates(env, 20),
    env.DB.prepare(
      `SELECT
         (SELECT COUNT(*) FROM updates WHERE read_at IS NULL AND dismissed_at IS NULL AND (expires_at IS NULL OR expires_at > ?)) AS unread,
         (SELECT COUNT(*) FROM todos WHERE done = 0 AND deleted_at IS NULL AND (snoozed_until IS NULL OR snoozed_until <= ?)) AS open,
         (SELECT COUNT(*) FROM asks WHERE state = 'pending' AND (snoozed_until IS NULL OR snoozed_until <= ?) AND (expires_at IS NULL OR expires_at > ?)) AS asks,
         (SELECT COUNT(DISTINCT project_id) FROM asks WHERE project_id IS NOT NULL AND state = 'pending') AS projects`,
    ).bind(now, now, now, now).first<{ unread: number; open: number; asks: number; projects: number }>(),
    listLiveActivities(env, 'device'),
  ]);
  const active = todos.filter((t) => !t.snoozed_until || Date.parse(t.snoozed_until) <= now);
  const dated = active.filter((t) => t.due_at).sort((a, b) => a.due_at!.localeCompare(b.due_at!));
  const endOfToday = time(today, 'today', tz, true)! + 60_000;
  // Yesterday is included for overnight items (e.g. a shift ending at 2 AM).
  const upcoming = [...yesterday.schedule, ...day.schedule, ...tomorrow.schedule].filter((s) => {
    if (s.all_day || !s.start) return false;
    const end = s.end ? Date.parse(s.end) : Date.parse(s.start) + 3600_000;
    return end > now;
  }).sort((a, b) => (a.start ?? '').localeCompare(b.start ?? ''));
  // An open ride with no update for 3 hours is stale: widgets must not keep saying "on it".
  const ride = actions.find((a) => {
    const age = now - Date.parse(a.updated_at!);
    return a.type === 'ride_home' && (a.open ? age < 3 * 3600_000 : age < 30 * 60_000);
  }) ?? null;
  const unread = updates.filter((u) => !u.read);
  return {
    now: new Date(now).toISOString(),
    timezone: tz,
    next_due: dated[0] ?? null,
    overdue_count: dated.filter((t) => Date.parse(t.due_at!) < now && !t.no_late_label).length,
    due_today_count: dated.filter((t) => Date.parse(t.due_at!) < endOfToday).length,
    open_count: counts?.open ?? active.length,
    todos: active.slice(0, 20),
    next_event: upcoming[0] ?? null,
    /** New (additive): the next few events, for agenda widgets. */
    events: upcoming.slice(0, 6),
    ride,
    agent_status: status.current,
    unread_count: counts?.unread ?? unread.length,
    latest_urgent: unread.find((u) => u.priority === 'urgent' || u.priority === 'high') ?? null,
    /** New (additive): the agent's Live Activities (running ones plus ones that ended in the last 30 minutes, plus ones still within their dismiss_in_minutes linger (at least 30 minutes)). */
    live_activities: live,
    /** New (additive): the accent colour picked on the phone, so the watch matches it. */
    theme: await getTheme(env),
    /** New (v5): questions and approvals waiting on you, and projects that need your answer (for the watch). */
    waiting_count: counts?.asks ?? 0,
    projects_needing_you: counts?.projects ?? 0,
  };
}

// ---- Home -----------------------------------------------------------------------

export interface Home {
  label: string;
  address: string;
  lat: number;
  lon: number;
}

export async function getHome(env: Env): Promise<Home | null> {
  const raw = await env.DB.prepare("SELECT value FROM settings WHERE key = 'home'").first<string>('value');
  return raw ? (JSON.parse(raw) as Home) : null;
}

export async function setHome(env: Env, home: Home | null): Promise<void> {
  if (home) await env.DB.prepare("INSERT INTO settings (key, value) VALUES ('home', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value").bind(JSON.stringify(home)).run();
  else await env.DB.prepare("DELETE FROM settings WHERE key = 'home'").run();
}

// ---- Settings ----------------------------------------------------------------

export async function getSetting(env: Env, key: string): Promise<string | null> {
  return env.DB.prepare('SELECT value FROM settings WHERE key = ?').bind(key).first<string>('value');
}

export async function putSetting(env: Env, key: string, value: string): Promise<void> {
  await env.DB.prepare('INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value')
    .bind(key, value)
    .run();
}

export const REMINDER_LEADS = [0, 15, 60, 180, 1440];

export async function reminderLeadMinutes(env: Env): Promise<number> {
  const stored = await getSetting(env, 'reminder_lead_minutes');
  return stored !== null && REMINDER_LEADS.includes(Number(stored)) ? Number(stored) : 60;
}

const HHMM = /^([01]\d|2[0-3]):([0-5]\d)$/;

export interface QuietHours {
  enabled: boolean;
  start: string;
  end: string;
}

export async function quietHours(env: Env): Promise<QuietHours> {
  const [enabled, start, end] = await Promise.all(['quiet_enabled', 'quiet_start', 'quiet_end'].map((k) => getSetting(env, k)));
  return { enabled: enabled !== '0', start: start && HHMM.test(start) ? start : '23:00', end: end && HHMM.test(end) ? end : '08:00' };
}

export function parseQuietHours(v: unknown): Partial<QuietHours> {
  if (typeof v !== 'object' || v === null || Array.isArray(v)) throw new HttpError(400, 'quiet_hours must be an object');
  const q = v as Body;
  const out: Partial<QuietHours> = {};
  if ('enabled' in q) out.enabled = bool(q.enabled, 'quiet_hours.enabled', true);
  for (const k of ['start', 'end'] as const) {
    if (k in q) {
      if (typeof q[k] !== 'string' || !HHMM.test(q[k] as string)) throw new HttpError(400, `quiet_hours.${k} must look like 23:00`);
      out[k] = q[k] as string;
    }
  }
  return out;
}

export async function putQuietHours(env: Env, q: Partial<QuietHours>): Promise<void> {
  if (q.enabled !== undefined) await putSetting(env, 'quiet_enabled', q.enabled ? '1' : '0');
  if (q.start) await putSetting(env, 'quiet_start', q.start);
  if (q.end) await putSetting(env, 'quiet_end', q.end);
}

export function isQuietAt(q: QuietHours, tz: string, now = Date.now()): boolean {
  if (!q.enabled) return false;
  const toMin = (t: string) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3));
  const [s, e, m] = [toMin(q.start), toMin(q.end), localMinutes(tz, now)];
  if (s === e) return false;
  return s < e ? m >= s && m < e : m >= s || m < e;
}

export const inQuietHours = async (env: Env, now = Date.now()) => isQuietAt(await quietHours(env), tzOf(env), now);

// ---- Deadline reminders (runs every minute from the cron trigger) ---------------

export interface DueReminder {
  id: string;
  title: string;
  due_at: number;
  priority: Priority;
  kind: 'early' | 'due' | 'snooze_over';
}

/** Claims reminders that are due now so each one is sent exactly once. */
export async function claimDueReminders(env: Env, now = Date.now()): Promise<DueReminder[]> {
  const lead = await reminderLeadMinutes(env);
  // Snoozed to-dos keep quiet until the snooze ends.
  const open = 'done = 0 AND deleted_at IS NULL AND due_at IS NOT NULL AND (snoozed_until IS NULL OR snoozed_until <= ?)';
  const due = await env.DB.prepare(
    `UPDATE todos SET due_reminded_at = ?, early_reminded_at = COALESCE(early_reminded_at, ?)
     WHERE ${open} AND due_reminded_at IS NULL AND due_at <= ? AND due_at > ?
     RETURNING id, title, due_at, priority`,
  )
    .bind(now, now, now, now, now - 6 * 3600_000) // don't nag about things that were due hours ago
    .all<Omit<DueReminder, 'kind'>>();
  const early = lead
    ? await env.DB.prepare(
        `UPDATE todos SET early_reminded_at = ?
         WHERE ${open} AND early_reminded_at IS NULL AND due_reminded_at IS NULL AND due_at > ? AND due_at <= ?
         RETURNING id, title, due_at, priority`,
      )
        .bind(now, now, now, now + lead * 60_000)
        .all<Omit<DueReminder, 'kind'>>()
    : { results: [] };
  // Snooze just ended: one nudge (skipped if a deadline reminder for it goes out now anyway).
  const dueIds = new Set([...due.results, ...early.results].map((r) => r.id));
  const woke = await env.DB.prepare(
    `UPDATE todos SET snooze_notified_at = ?
     WHERE done = 0 AND deleted_at IS NULL AND snoozed_until IS NOT NULL AND snooze_notified_at IS NULL
       AND snoozed_until <= ? AND snoozed_until > ?
     RETURNING id, title, due_at, priority`,
  )
    .bind(now, now, now - 6 * 3600_000)
    .all<Omit<DueReminder, 'kind'>>();
  return [
    ...due.results.map((r) => ({ ...r, kind: 'due' as const })),
    ...early.results.map((r) => ({ ...r, kind: 'early' as const })),
    ...woke.results.filter((r) => !dueIds.has(r.id)).map((r) => ({ ...r, kind: 'snooze_over' as const })),
  ];
}

// ---- Housekeeping ----------------------------------------------------------

export async function prune(env: Env): Promise<void> {
  const now = Date.now();
  await env.DB.batch([
    env.DB.prepare('DELETE FROM updates WHERE created_at < ? OR (expires_at IS NOT NULL AND expires_at < ?)').bind(now - 30 * 86_400_000, now - 86_400_000),
    // Deleted to-dos from an agent sync are kept longer so re-syncs don't bring them back.
    env.DB.prepare('DELETE FROM todos WHERE deleted_at IS NOT NULL AND ((external_id IS NULL AND deleted_at < ?) OR deleted_at < ?)').bind(now - 30 * DAY, now - 180 * DAY),
    // Only past days: a far-future day filled in long ago must survive.
    env.DB.prepare('DELETE FROM days WHERE updated_at < ? AND date < ?').bind(now - 60 * DAY, new Date(now - 60 * DAY).toISOString().slice(0, 10)),
    env.DB.prepare('DELETE FROM geocode_cache WHERE created_at < ? OR (lat IS NULL AND created_at < ?)').bind(now - 30 * DAY, now - DAY),
    // Your pickup location is only needed while the ride is happening.
    env.DB.prepare(
      "UPDATE actions SET pickup_lat = NULL, pickup_lon = NULL, pickup_accuracy_m = NULL WHERE pickup_lat IS NOT NULL AND status NOT IN ('pending', 'acknowledged', 'in_progress', 'waiting') AND updated_at < ?",
    ).bind(now - DAY),
    env.DB.prepare('DELETE FROM pairing_codes WHERE expires_at < ?').bind(now),
    env.DB.prepare('DELETE FROM seen_signatures WHERE expires_at < ?').bind(now),
    env.DB.prepare('DELETE FROM notes WHERE created_at < ? AND (handled_at IS NOT NULL OR deleted_at IS NOT NULL)').bind(now - 30 * DAY),
    env.DB.prepare('DELETE FROM actions WHERE created_at < ?').bind(now - 30 * DAY),
    env.DB.prepare('DELETE FROM watch_pairings WHERE expires_at < ?').bind(now - DAY),
    // Live Activities: end any that ran out without being read, then forget finished ones after a week.
    env.DB.prepare(EXPIRE_LIVE_SQL).bind(now),
    env.DB.prepare("DELETE FROM live_activities WHERE state != 'active' AND ended_at < ?").bind(now - 7 * DAY),
    ...pruneAsksAndAlerts(env, now),
    ...pruneMapPlaces(env, now),
    ...pruneTravelLegs(env, now),
    ...pruneChanges(env, now),
    ...pruneRecords(env, now),
  ]);
}
