import { newId } from './crypto';
import { Body, Env, HttpError, PRIORITIES, bool, httpsUrl, iso, oneOf, plain, requiredStr, str, time } from './lib';

const tzOf = (env: Env) => env.TIMEZONE || 'America/Chicago';
const DAY = 86_400_000;

// ---- Asks: things waiting on you (a question, a yes/no approval, a draft to send) ------

export const ASK_KINDS = ['question', 'approval', 'draft'] as const;
export const ASK_STATES = ['pending', 'answered', 'cancelled', 'expired'] as const;
export const DRAFT_ANSWERS = ['send', 'revise', 'discard'] as const;
const DRAFT_CHANNELS = ['email', 'message'] as const;
const DEFAULT_OPTIONS: Record<string, string[]> = { question: ['Yes', 'No'], approval: ['Approve', 'Decline'] };
/** "Later" with no time given. */
const LATER_MS = 3 * 3600_000;

interface AskRow {
  id: string;
  key: string | null;
  kind: string;
  title: string;
  body: string | null;
  options: string | null;
  draft_channel: string | null;
  draft_to: string | null;
  draft_subject: string | null;
  draft_body: string | null;
  url: string | null;
  priority: string;
  state: string;
  answer: string | null;
  answer_text: string | null;
  edited_subject: string | null;
  edited_body: string | null;
  snoozed_until: number | null;
  expires_at: number | null;
  answered_at: number | null;
  handled_at: number | null;
  agent_note: string | null;
  project_id?: string | null;
  created_at: number;
  updated_at: number;
}

const askOut = (r: AskRow) => ({
  id: r.id,
  key: r.key,
  kind: r.kind,
  title: r.title,
  body: r.body,
  options: r.options ? (JSON.parse(r.options) as string[]) : [],
  draft:
    r.kind === 'draft'
      ? { channel: r.draft_channel ?? 'email', to: r.draft_to, subject: r.draft_subject, body: r.draft_body ?? '' }
      : null,
  url: r.url,
  priority: r.priority,
  state: r.state,
  project_id: r.project_id ?? null,
  /** Pending but set aside with "Later" until this time. */
  snoozed_until: iso(r.snoozed_until),
  expires_at: iso(r.expires_at),
  answer:
    r.state === 'answered'
      ? {
        choice: r.answer,
        text: r.answer_text,
        // Only present when you changed the draft before sending: send these, not the original.
        edited: r.edited_subject !== null || r.edited_body !== null
          ? { subject: r.edited_subject ?? r.draft_subject, body: r.edited_body ?? r.draft_body ?? '' }
          : null,
        answered_at: iso(r.answered_at),
      }
      : null,
  handled: r.handled_at !== null,
  agent_note: r.agent_note,
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
});
export type Ask = ReturnType<typeof askOut>;

function parseOptions(v: unknown): string[] | null {
  if (v === undefined || v === null) return null;
  if (!Array.isArray(v) || v.length < 1 || v.length > 4) throw new HttpError(400, 'options must be an array of 1–4 button labels');
  const out = v.map((o, i) => plain(o, `options[${i}]`, 24));
  if (out.some((o) => !o)) throw new HttpError(400, 'options can’t be empty');
  const lower = out.map((o) => o!.toLowerCase());
  if (new Set(lower).size !== lower.length) throw new HttpError(400, 'options must be different from each other');
  // "Later" is always offered by the app and means "ask me again later", not an answer.
  if (lower.includes('later')) throw new HttpError(400, '"Later" is built in: leave it out of options');
  return out as string[];
}

interface DraftIn {
  channel: string;
  to: string | null;
  subject: string | null;
  body: string;
}

function parseDraft(v: unknown): DraftIn {
  if (typeof v !== 'object' || v === null || Array.isArray(v)) throw new HttpError(400, 'draft must be {to, subject, body, channel?}');
  const d = v as Body;
  return {
    channel: oneOf(d.channel, 'draft.channel', DRAFT_CHANNELS, 'email'),
    to: plain(d.to, 'draft.to', 300),
    subject: plain(d.subject, 'draft.subject', 300),
    body: requiredStr(d.body, 'draft.body', 20_000),
  };
}

export function parseAsk(b: Body, tz: string) {
  const kind = oneOf(b.kind, 'kind', ASK_KINDS, 'question');
  const draft = kind === 'draft' ? parseDraft(b.draft) : null;
  if (kind !== 'draft' && b.draft !== undefined && b.draft !== null) throw new HttpError(400, 'draft only goes with kind "draft"');
  const options = kind === 'draft' ? null : parseOptions(b.options) ?? DEFAULT_OPTIONS[kind];
  const expires = time(b.expires_at, 'expires_at', tz, true);
  if (expires !== null && expires <= Date.now()) throw new HttpError(400, 'expires_at must be in the future');
  return {
    key: str(b.key, 'key', 200),
    kind,
    title: plain(b.title, 'title', 200) ?? (() => { throw new HttpError(400, 'title is required'); })(),
    body: str(b.body, 'body', 4000),
    options,
    draft,
    url: httpsUrl(b.url, 'url'),
    priority: oneOf(b.priority, 'priority', PRIORITIES, 'normal'),
    expires_at: expires,
    notify: bool(b.notify, 'notify', true),
    /** New (v5): the project this question or approval belongs to. */
    project_id: str(b.project_id, 'project_id', 64),
  };
}

/** Pending asks past their expires_at become "expired" (done on read, so no timer is needed). */
async function expireAsks(env: Env) {
  await env.DB.prepare("UPDATE asks SET state = 'expired', updated_at = ? WHERE state = 'pending' AND expires_at IS NOT NULL AND expires_at <= ?")
    .bind(Date.now(), Date.now())
    .run();
}

export async function getAsk(env: Env, id: string): Promise<Ask> {
  await expireAsks(env);
  const row = await env.DB.prepare('SELECT * FROM asks WHERE id = ?').bind(id).first<AskRow>();
  if (!row) throw new HttpError(404, 'Ask not found');
  return askOut(row);
}

/** Posting the same `key` again while it's still pending updates that one instead of adding another. */
export async function createAsk(env: Env, a: ReturnType<typeof parseAsk>): Promise<{ ask: Ask; updated: boolean }> {
  const now = Date.now();
  await expireAsks(env);
  const fields = [a.kind, a.title, a.body, a.options ? JSON.stringify(a.options) : null, a.draft?.channel ?? null, a.draft?.to ?? null,
    a.draft?.subject ?? null, a.draft?.body ?? null, a.url, a.priority, a.expires_at];
  if (a.key) {
    const existing = await env.DB.prepare("SELECT id FROM asks WHERE key = ? AND state = 'pending'").bind(a.key).first<{ id: string }>();
    if (existing) {
      await env.DB.prepare(
        `UPDATE asks SET kind = ?, title = ?, body = ?, options = ?, draft_channel = ?, draft_to = ?, draft_subject = ?, draft_body = ?,
         url = ?, priority = ?, expires_at = ?, updated_at = ? WHERE id = ?`,
      ).bind(...fields, now, existing.id).run();
      return { ask: await getAsk(env, existing.id), updated: true };
    }
  }
  const id = newId('ask');
  try {
    await env.DB.prepare(
      `INSERT INTO asks (id, key, kind, title, body, options, draft_channel, draft_to, draft_subject, draft_body, url, priority, expires_at, created_at, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).bind(id, a.key, ...fields, now, now).run();
  } catch (e) {
    // Another request with the same key got in first: this one now updates that ask.
    if (a.key && String(e).includes('UNIQUE')) return createAsk(env, a);
    throw e;
  }
  return { ask: await getAsk(env, id), updated: false };
}

export type AskFilter = 'pending' | 'answered' | 'unhandled' | 'all';

/**
 * pending: waiting on you (including ones set aside with Later). answered: you replied.
 * unhandled: answered but the agent hasn't marked it handled yet. all: everything recent.
 */
export async function listAsks(env: Env, filter: AskFilter, limit = 50): Promise<Ask[]> {
  await expireAsks(env);
  const where = {
    pending: "state = 'pending'",
    answered: "state = 'answered'",
    unhandled: "state = 'answered' AND handled_at IS NULL",
    all: '1 = 1',
  }[filter];
  const { results } = await env.DB.prepare(`SELECT * FROM asks WHERE ${where} ORDER BY created_at DESC LIMIT ?`).bind(limit).all<AskRow>();
  return results.map(askOut);
}

/** For the phone: everything pending, plus what you answered in the last day (so it can show "Sent"). */
export async function listAsksForDevice(env: Env): Promise<Ask[]> {
  await expireAsks(env);
  const { results } = await env.DB.prepare(
    `SELECT * FROM asks WHERE state = 'pending' OR (state = 'answered' AND answered_at > ?) ORDER BY created_at DESC LIMIT 60`,
  ).bind(Date.now() - DAY).all<AskRow>();
  return results.map(askOut);
}

async function pendingAsk(env: Env, id: string): Promise<Ask> {
  const ask = await getAsk(env, id);
  if (ask.state !== 'pending') throw new HttpError(409, `This was already ${ask.state}`);
  return ask;
}

/** Your answer, from the phone. */
export async function answerAsk(env: Env, id: string, b: Body): Promise<Ask> {
  const ask = await pendingAsk(env, id);
  const text = str(b.text, 'text', 4000);
  let choice: string;
  let editedSubject: string | null = null;
  let editedBody: string | null = null;
  if (ask.kind === 'draft') {
    choice = oneOf(b.choice, 'choice', DRAFT_ANSWERS, 'send');
    if (b.choice === undefined || b.choice === null) throw new HttpError(400, 'choice is required (send, revise or discard)');
    if (choice === 'revise' && !text) throw new HttpError(400, 'Say what to change in text');
    if (choice === 'send') {
      // An empty subject is stored as '' (NULL would mean "unchanged" and bring the original back).
      const subject = 'subject' in b ? (plain(b.subject, 'subject', 300) ?? '') : ask.draft!.subject;
      const body = 'body' in b ? requiredStr(b.body, 'body', 20_000) : ask.draft!.body;
      if (subject !== ask.draft!.subject || body !== ask.draft!.body) {
        editedSubject = subject;
        editedBody = body;
      }
    }
  } else {
    const raw = plain(b.choice, 'choice', 24);
    if (raw) {
      const match = ask.options.find((o) => o.toLowerCase() === raw.toLowerCase());
      if (!match) throw new HttpError(400, `choice must be one of: ${ask.options.join(', ')}`);
      choice = match;
    } else if (text) {
      choice = 'reply';
    } else {
      throw new HttpError(400, 'Send a choice, a text reply, or both');
    }
  }
  const now = Date.now();
  // Only if still pending: two taps from two devices can't both answer.
  const res = await env.DB.prepare(
    `UPDATE asks SET state = 'answered', answer = ?, answer_text = ?, edited_subject = ?, edited_body = ?, answered_at = ?, snoozed_until = NULL, updated_at = ?
     WHERE id = ? AND state = 'pending'`,
  ).bind(choice, text, editedSubject, editedBody, now, now, id).run();
  if (!res.meta.changes) throw new HttpError(409, 'This was already answered');
  return getAsk(env, id);
}

/** "Later": hides it until `until` (default 3 hours, at most a week). */
export async function snoozeAsk(env: Env, id: string, b: Body): Promise<Ask> {
  await pendingAsk(env, id);
  const now = Date.now();
  const until = time(b.until, 'until', tzOf(env)) ?? now + LATER_MS;
  if (until <= now) throw new HttpError(400, 'until must be in the future');
  if (until > now + 7 * DAY) throw new HttpError(400, 'until can be at most a week away');
  await env.DB.prepare('UPDATE asks SET snoozed_until = ?, updated_at = ? WHERE id = ?').bind(until, now, id).run();
  return getAsk(env, id);
}

/** The agent changes a pending ask, records a note, or marks your answer handled. */
export async function patchAsk(env: Env, id: string, b: Body): Promise<Ask> {
  const ask = await getAsk(env, id);
  const sets: string[] = [];
  const vals: unknown[] = [];
  const content = ['title', 'body', 'options', 'draft', 'url', 'priority', 'expires_at'].filter((k) => k in b);
  if (content.length) {
    if (ask.state !== 'pending') throw new HttpError(409, `Only pending asks can be changed (this one is ${ask.state})`);
    if ('title' in b) {
      const t = plain(b.title, 'title', 200);
      if (!t) throw new HttpError(400, 'title can’t be empty');
      sets.push('title = ?'), vals.push(t);
    }
    if ('body' in b) sets.push('body = ?'), vals.push(str(b.body, 'body', 4000));
    if ('options' in b) {
      if (ask.kind === 'draft') throw new HttpError(400, 'drafts have no options');
      sets.push('options = ?'), vals.push(JSON.stringify(parseOptions(b.options) ?? DEFAULT_OPTIONS[ask.kind]));
    }
    if ('draft' in b) {
      if (ask.kind !== 'draft') throw new HttpError(400, 'draft only goes with kind "draft"');
      const d = parseDraft(b.draft);
      sets.push('draft_channel = ?, draft_to = ?, draft_subject = ?, draft_body = ?'), vals.push(d.channel, d.to, d.subject, d.body);
    }
    if ('url' in b) sets.push('url = ?'), vals.push(httpsUrl(b.url, 'url'));
    if ('priority' in b) sets.push('priority = ?'), vals.push(oneOf(b.priority, 'priority', PRIORITIES, 'normal'));
    if ('expires_at' in b) {
      const at = time(b.expires_at, 'expires_at', tzOf(env), true);
      if (at !== null && at <= Date.now()) throw new HttpError(400, 'expires_at must be in the future');
      sets.push('expires_at = ?'), vals.push(at);
    }
  }
  if ('handled' in b) {
    const handled = bool(b.handled, 'handled', true);
    if (handled && ask.state !== 'answered') throw new HttpError(409, 'Only answered asks can be marked handled');
    sets.push('handled_at = ?'), vals.push(handled ? Date.now() : null);
  }
  if ('note' in b) sets.push('agent_note = ?'), vals.push(plain(b.note, 'note', 140));
  if (!sets.length) throw new HttpError(400, 'Nothing to change');
  // Content edits must still find the ask pending when they land (it may have been answered a moment ago).
  const res = await env.DB.prepare(
    `UPDATE asks SET ${sets.join(', ')}, updated_at = ? WHERE id = ?${content.length ? " AND state = 'pending'" : ''}`,
  ).bind(...vals, Date.now(), id).run();
  if (content.length && !res.meta.changes) throw new HttpError(409, 'This was answered before your change arrived');
  return getAsk(env, id);
}

/** The agent withdraws it (sorted out some other way). */
export async function cancelAsk(env: Env, id: string, b: Body): Promise<Ask> {
  await pendingAsk(env, id);
  const note = 'note' in b ? plain(b.note, 'note', 140) : null;
  const res = await env.DB.prepare("UPDATE asks SET state = 'cancelled', agent_note = COALESCE(?, agent_note), updated_at = ? WHERE id = ? AND state = 'pending'")
    .bind(note, Date.now(), id)
    .run();
  if (!res.meta.changes) throw new HttpError(409, 'This was already answered or cancelled');
  return getAsk(env, id);
}

/** What the notification says when a new ask arrives. */
export function askPush(ask: Ask): { title: string; body: string | null } {
  if (ask.kind === 'draft') {
    const to = ask.draft?.to ? ` to ${ask.draft.to}` : '';
    return { title: `Draft ready${to}`, body: ask.title };
  }
  return { title: ask.title, body: ask.body ?? (ask.kind === 'approval' ? 'Needs your OK' : null) };
}

// ---- "Tell me when": things you asked the agent to watch for ---------------------------------

export const ALERT_STATES = ['active', 'fired', 'cancelled'] as const;

interface AlertRow {
  id: string;
  text: string;
  state: string;
  agent_note: string | null;
  fired_title: string | null;
  fired_body: string | null;
  fired_at: number | null;
  fire_count: number;
  expires_at: number | null;
  created_at: number;
  updated_at: number;
}

const alertOut = (r: AlertRow) => ({
  id: r.id,
  text: r.text,
  state: r.state,
  agent_note: r.agent_note,
  last_fired: r.fired_at ? { title: r.fired_title, body: r.fired_body, at: iso(r.fired_at) } : null,
  fire_count: r.fire_count,
  expires_at: iso(r.expires_at),
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
});
export type Alert = ReturnType<typeof alertOut>;

/** Active alerts past their expires_at are cancelled (done on read). */
async function expireAlerts(env: Env) {
  const now = Date.now();
  await env.DB.prepare(
    "UPDATE alerts SET state = 'cancelled', agent_note = COALESCE(agent_note, 'Expired'), updated_at = ? WHERE state = 'active' AND expires_at IS NOT NULL AND expires_at <= ?",
  ).bind(now, now).run();
}

export async function getAlert(env: Env, id: string): Promise<Alert> {
  await expireAlerts(env);
  const row = await env.DB.prepare('SELECT * FROM alerts WHERE id = ?').bind(id).first<AlertRow>();
  if (!row) throw new HttpError(404, 'Alert not found');
  return alertOut(row);
}

export async function createAlert(env: Env, b: Body): Promise<Alert> {
  const text = plain(b.text, 'text', 300);
  if (!text) throw new HttpError(400, 'text is required');
  const expires = time(b.expires_at, 'expires_at', tzOf(env), true);
  if (expires !== null && expires <= Date.now()) throw new HttpError(400, 'expires_at must be in the future');
  const { n } = (await env.DB.prepare("SELECT COUNT(*) AS n FROM alerts WHERE state = 'active'").first<{ n: number }>())!;
  if (n >= 50) throw new HttpError(409, 'You have 50 active alerts. Cancel some first.');
  const id = newId('alrt');
  const now = Date.now();
  await env.DB.prepare('INSERT INTO alerts (id, text, expires_at, created_at, updated_at) VALUES (?, ?, ?, ?, ?)')
    .bind(id, text, expires, now, now)
    .run();
  return getAlert(env, id);
}

/** active: still watching. recent: active plus anything that fired or ended in the last 3 days. */
export async function listAlerts(env: Env, filter: 'active' | 'recent' | 'all', limit = 50): Promise<Alert[]> {
  await expireAlerts(env);
  const where = { active: "state = 'active'", recent: "state = 'active' OR updated_at > ?", all: '1 = 1' }[filter];
  const stmt = env.DB.prepare(`SELECT * FROM alerts WHERE ${where} ORDER BY (state = 'active') DESC, created_at DESC LIMIT ?`);
  const { results } = await (filter === 'recent' ? stmt.bind(Date.now() - 3 * DAY, limit) : stmt.bind(limit)).all<AlertRow>();
  return results.map(alertOut);
}

export async function cancelAlert(env: Env, id: string, note: string | null = null): Promise<Alert> {
  const alert = await getAlert(env, id);
  if (alert.state !== 'active') throw new HttpError(409, `This alert is already ${alert.state}`);
  const res = await env.DB.prepare("UPDATE alerts SET state = 'cancelled', agent_note = COALESCE(?, agent_note), updated_at = ? WHERE id = ? AND state = 'active'")
    .bind(note, Date.now(), id)
    .run();
  if (!res.meta.changes) throw new HttpError(409, `This alert is already ${alert.state}`);
  return getAlert(env, id);
}

export async function noteAlert(env: Env, id: string, b: Body): Promise<Alert> {
  await getAlert(env, id);
  if (!('note' in b)) throw new HttpError(400, 'Nothing to change');
  await env.DB.prepare('UPDATE alerts SET agent_note = ?, updated_at = ? WHERE id = ?').bind(plain(b.note, 'note', 140), Date.now(), id).run();
  return getAlert(env, id);
}

/** It happened. Records it; keep_watching leaves it active for next time (e.g. "every time X emails"). */
export async function fireAlert(env: Env, id: string, b: Body): Promise<{ alert: Alert; title: string; body: string | null; url: string | null }> {
  const alert = await getAlert(env, id);
  if (alert.state !== 'active') throw new HttpError(409, `This alert is already ${alert.state}`);
  const title = plain(b.title, 'title', 200) ?? alert.text;
  const body = str(b.body, 'body', 4000);
  const url = httpsUrl(b.url, 'url');
  const keep = bool(b.keep_watching, 'keep_watching', false);
  const now = Date.now();
  // Only one fire wins: a second request at the same moment finds the alert no longer active.
  const res = await env.DB.prepare(
    "UPDATE alerts SET state = ?, fired_title = ?, fired_body = ?, fired_at = ?, fire_count = fire_count + 1, updated_at = ? WHERE id = ? AND state = 'active'",
  ).bind(keep ? 'active' : 'fired', title, body, now, now, id).run();
  if (!res.meta.changes) throw new HttpError(409, 'This alert is already fired or cancelled');
  return { alert: await getAlert(env, id), title, body, url };
}

export function pruneAsksAndAlerts(env: Env, now: number) {
  return [
    env.DB.prepare("DELETE FROM asks WHERE state != 'pending' AND updated_at < ?").bind(now - 60 * DAY),
    env.DB.prepare("DELETE FROM alerts WHERE state != 'active' AND updated_at < ?").bind(now - 60 * DAY),
  ];
}
