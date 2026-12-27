import { newId } from './crypto';
import { Env, HttpError, iso } from './lib';

const DAY = 86_400_000;

// ---- Changes feed: every user-side change, with a cursor and stable ids ------------------

/** The thing an event is about: "todo.completed" → todo, with its id taken from the payload. */
function subjectOf(event: string, data: Record<string, unknown>): { entity: string; entityId: string | null } {
  const entity = event.split('.')[0];
  const obj = data[entity];
  const id =
    (obj && typeof obj === 'object' && typeof (obj as { id?: unknown }).id === 'string' ? (obj as { id: string }).id : null) ??
    (typeof data[`${entity}_id`] === 'string' ? (data[`${entity}_id`] as string) : null) ??
    (typeof data.id === 'string' ? (data.id as string) : null);
  return { entity, entityId: id };
}

const DELETED = /\.(deleted|removed)$/;

/** Saves the change before anything is sent anywhere, so a webhook that fails never loses it. Returns its id. */
export async function recordChange(env: Env, event: string, data: unknown): Promise<{ id: string; seq: number }> {
  const id = newId('evt');
  const d = (data && typeof data === 'object' ? data : {}) as Record<string, unknown>;
  const { entity, entityId } = subjectOf(event, d);
  const row = await env.DB.prepare(
    `INSERT INTO changes (id, event, entity, entity_id, revision, deleted, data, created_at)
     VALUES (?, ?, ?, ?, (SELECT COALESCE(MAX(revision), 0) + 1 FROM changes WHERE entity = ? AND entity_id IS ?), ?, ?, ?)
     RETURNING seq`,
  )
    .bind(id, event, entity, entityId, entity, entityId, DELETED.test(event) ? 1 : 0, JSON.stringify(d), Date.now())
    .first<{ seq: number }>();
  return { id, seq: row?.seq ?? 0 };
}

interface ChangeRow {
  seq: number;
  id: string;
  event: string;
  entity: string;
  entity_id: string | null;
  revision: number;
  deleted: number;
  data: string;
  created_at: number;
}

const changeOut = (r: ChangeRow) => ({
  id: r.id,
  cursor: String(r.seq),
  event: r.event,
  entity: r.entity,
  entity_id: r.entity_id,
  revision: r.revision,
  deleted: r.deleted === 1,
  data: JSON.parse(r.data) as unknown,
  created_at: iso(r.created_at),
});

function cursorOf(v: string | null): number {
  if (v === null || v === '') return 0;
  if (!/^\d{1,15}$/.test(v)) throw new HttpError(400, 'after must be a cursor from an earlier response');
  return Number(v);
}

/** Changes after `after`, oldest first. Read again from `next_cursor`; nothing is skipped or repeated. */
export async function listChanges(env: Env, after: string | null, limit = 100) {
  const from = cursorOf(after);
  const { results } = await env.DB.prepare('SELECT * FROM changes WHERE seq > ? ORDER BY seq LIMIT ?').bind(from, limit + 1).all<ChangeRow>();
  const page = results.slice(0, limit);
  const oldest = await env.DB.prepare('SELECT MIN(seq) AS s FROM changes').first<{ s: number | null }>();
  return {
    changes: page.map(changeOut),
    next_cursor: String(page.length ? page[page.length - 1].seq : from),
    has_more: results.length > limit,
    // Changes are kept 30 days: a cursor older than that may have missed some.
    gap: from > 0 && oldest?.s != null && oldest.s > from + 1,
  };
}

/** The agent confirms it has handled everything up to `cursor`. Until then the phone shows those as queued. */
export async function ackChanges(env: Env, cursor: unknown, agentId: string | null = null) {
  if (typeof cursor !== 'string' && typeof cursor !== 'number') throw new HttpError(400, 'cursor is required');
  const seq = cursorOf(String(cursor));
  const latest = await latestSeq(env);
  if (seq > latest) throw new HttpError(400, 'cursor is ahead of the feed');
  const now = Date.now();
  // A connected agent keeps its own place. Only your personal agent's acknowledgement counts as
  // "picked up" on the phone, so another agent reading the feed never marks your requests as seen.
  if (agentId) {
    await env.DB.prepare(
      `INSERT INTO settings (key, value) VALUES (?, ?)
       ON CONFLICT (key) DO UPDATE SET value = excluded.value WHERE CAST(json_extract(settings.value, '$.seq') AS INTEGER) < ?`,
    ).bind(`changes_ack:${agentId}`, JSON.stringify({ seq, at: now }), seq).run();
    return deliveryStatus(env);
  }
  // Never moves backwards: an old acknowledgement arriving late changes nothing.
  await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO settings (key, value) VALUES ('changes_ack', ?)
       ON CONFLICT (key) DO UPDATE SET value = excluded.value WHERE CAST(json_extract(settings.value, '$.seq') AS INTEGER) < ?`,
    ).bind(JSON.stringify({ seq, at: now }), seq),
    env.DB.prepare(
      `UPDATE actions SET agent_seen_at = ? WHERE agent_seen_at IS NULL AND id IN
         (SELECT entity_id FROM changes WHERE entity = 'action' AND seq <= ?)`,
    ).bind(now, seq),
  ]);
  return deliveryStatus(env);
}

async function latestSeq(env: Env): Promise<number> {
  return (await env.DB.prepare('SELECT MAX(seq) AS s FROM changes').first<{ s: number | null }>())?.s ?? 0;
}

/** What the phone shows: how many changes are still waiting for the agent, and when it last checked in. */
export async function deliveryStatus(env: Env) {
  const raw = (await env.DB.prepare("SELECT value FROM settings WHERE key = 'changes_ack'").first<{ value: string }>())?.value;
  const ack = raw ? (JSON.parse(raw) as { seq: number; at: number }) : null;
  const latest = await latestSeq(env);
  const queued = (await env.DB.prepare('SELECT COUNT(*) AS n FROM changes WHERE seq > ?').bind(ack?.seq ?? 0).first<{ n: number }>())?.n ?? 0;
  const lastRead = await env.DB.prepare("SELECT value FROM settings WHERE key = 'agent_last_read'").first<{ value: string }>();
  return {
    latest_cursor: String(latest),
    acknowledged_cursor: ack ? String(ack.seq) : null,
    acknowledged_at: iso(ack?.at),
    queued,
    agent_last_checked_at: iso(lastRead ? Number(lastRead.value) : null),
  };
}

/** Any agent read counts as checking in (shown as "last checked"), but only an ack clears the queue. */
export async function noteAgentRead(env: Env): Promise<void> {
  await env.DB.prepare("INSERT INTO settings (key, value) VALUES ('agent_last_read', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
    .bind(String(Date.now()))
    .run();
}

export const pruneChanges = (env: Env, now: number) => [
  env.DB.prepare('DELETE FROM changes WHERE created_at < ?').bind(now - 30 * DAY),
  env.DB.prepare('DELETE FROM request_events WHERE created_at < ?').bind(now - 60 * DAY),
];

// ---- Request history: received → started → waiting → succeeded / failed --------------------

export const STAGES = ['received', 'started', 'waiting', 'succeeded', 'failed', 'cancelled'] as const;

/** Maps an action status onto the stage shown in the history. */
export const stageFor = (status: string) =>
  ({ pending: 'received', acknowledged: 'started', in_progress: 'started', waiting: 'waiting', done: 'succeeded', failed: 'failed', cancelled: 'cancelled' })[status] ??
  'received';

export async function addStage(env: Env, type: 'action' | 'capture' | 'project', id: string, stage: string, note: string | null = null, error: string | null = null) {
  await env.DB.prepare('INSERT INTO request_events (id, subject_type, subject_id, stage, note, error, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind(newId('rev'), type, id, stage, note, error, Date.now())
    .run();
}

interface StageRow {
  subject_id: string;
  stage: string;
  note: string | null;
  error: string | null;
  created_at: number;
}

export async function historyFor(env: Env, type: string, ids: string[]) {
  const out = new Map<string, { stage: string; note: string | null; error: string | null; at: string | null }[]>();
  if (!ids.length) return out;
  const { results } = await env.DB.prepare(
    `SELECT subject_id, stage, note, error, created_at FROM request_events
     WHERE subject_type = ? AND subject_id IN (${ids.map(() => '?').join(', ')}) ORDER BY created_at, rowid`,
  )
    .bind(type, ...ids)
    .all<StageRow>();
  for (const r of results) {
    const list = out.get(r.subject_id) ?? [];
    list.push({ stage: r.stage, note: r.note, error: r.error, at: iso(r.created_at) });
    out.set(r.subject_id, list);
  }
  return out;
}

/** A client-chosen id for one request, so a retry after a dropped connection can't make a second one. */
export function requestId(v: unknown): string | null {
  if (v === undefined || v === null || v === '') return null;
  if (typeof v !== 'string' || !/^[A-Za-z0-9_.:-]{8,80}$/.test(v)) throw new HttpError(400, 'request_id must be 8-80 letters, digits or -_.:');
  return v;
}
