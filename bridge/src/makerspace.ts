import { newId } from './crypto';
import { Body, Env, HttpError, iso, oneOf, plain, requiredStr, str } from './lib';

// ---- Makerspace: a blank canvas where the agent builds whatever it wants -------------------------

export const MAKER_STATUSES = ['idea', 'building', 'shipped', 'paused', 'archived'] as const;
const JOURNAL_KINDS = ['note', 'milestone', 'idea', 'question'] as const;
const FEEDBACK_KINDS = ['love', 'keep_going', 'note'] as const;
const COLORS = ['red', 'orange', 'yellow', 'green', 'mint', 'teal', 'cyan', 'blue', 'indigo', 'purple', 'pink', 'brown', 'gray'] as const;
/** A version is one self-contained HTML page (inline scripts, styles and data: images). */
export const MAX_PAGE_BYTES = 1_500_000;
export const MAKER_MAX_BODY = 1_700_000;
const KEEP_VERSIONS = 20;

interface ProjectRow {
  id: string;
  key: string | null;
  title: string;
  tagline: string | null;
  description: string | null;
  symbol: string | null;
  color: string | null;
  status: string;
  version: number;
  created_at: number;
  updated_at: number;
}

const projectOut = (r: ProjectRow, extra: { unseen_feedback?: number; love?: number } = {}) => ({
  id: r.id,
  key: r.key,
  title: r.title,
  tagline: r.tagline,
  description: r.description,
  symbol: r.symbol,
  color: r.color,
  status: r.status,
  version: r.version,
  runnable: r.version > 0,
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
  love: extra.love ?? 0,
  unseen_feedback: extra.unseen_feedback ?? 0,
});

async function row(env: Env, id: string): Promise<ProjectRow> {
  const r = await env.DB.prepare('SELECT * FROM makerspace_projects WHERE id = ?').bind(id).first<ProjectRow>();
  if (!r) throw new HttpError(404, 'Project not found');
  return r;
}

function fields(b: Body, creating: boolean) {
  const out: Partial<ProjectRow> = {};
  if (creating || 'title' in b) out.title = requiredStr(b.title, 'title', 60);
  if ('tagline' in b) out.tagline = plain(b.tagline, 'tagline', 120);
  if ('description' in b) out.description = str(b.description, 'description', 4000);
  if ('symbol' in b) {
    const s = str(b.symbol, 'symbol', 60);
    if (s && !/^[a-z0-9]+(\.[a-z0-9]+)*$/.test(s)) throw new HttpError(400, 'symbol must be an SF Symbol name like sparkles or leaf.fill');
    out.symbol = s;
  }
  if ('color' in b) out.color = b.color === null ? null : oneOf(b.color, 'color', COLORS, 'blue');
  if ('status' in b) out.status = oneOf(b.status, 'status', MAKER_STATUSES, 'building');
  return out;
}

export async function listProjects(env: Env, includeArchived = false) {
  const { results } = await env.DB.prepare(
    `SELECT p.*,
       (SELECT COUNT(*) FROM makerspace_feedback f WHERE f.project_id = p.id AND f.seen_at IS NULL) AS unseen,
       (SELECT COUNT(*) FROM makerspace_feedback f WHERE f.project_id = p.id AND f.kind = 'love') AS love
     FROM makerspace_projects p ${includeArchived ? '' : "WHERE p.status != 'archived'"} ORDER BY p.updated_at DESC LIMIT 100`,
  ).all<ProjectRow & { unseen: number; love: number }>();
  return results.map((r) => projectOut(r, { unseen_feedback: r.unseen, love: r.love }));
}

/** A project with its journal, versions (without pages) and your reactions. */
export async function getProject(env: Env, id: string) {
  const r = await row(env, id);
  const [journal, versions, feedback] = await Promise.all([
    env.DB.prepare('SELECT * FROM makerspace_journal WHERE project_id = ? ORDER BY created_at DESC LIMIT 100').bind(id).all<{ id: string; kind: string; text: string; created_at: number }>(),
    env.DB.prepare('SELECT version, notes, created_at, LENGTH(html) AS bytes FROM makerspace_versions WHERE project_id = ? ORDER BY version DESC').bind(id).all<{ version: number; notes: string | null; created_at: number; bytes: number }>(),
    env.DB.prepare('SELECT * FROM makerspace_feedback WHERE project_id = ? ORDER BY created_at DESC LIMIT 100').bind(id).all<{ id: string; kind: string; text: string | null; created_at: number; seen_at: number | null }>(),
  ]);
  const love = feedback.results.filter((f) => f.kind === 'love').length;
  return {
    ...projectOut(r, { love, unseen_feedback: feedback.results.filter((f) => !f.seen_at).length }),
    journal: journal.results.map((j) => ({ id: j.id, kind: j.kind, text: j.text, created_at: iso(j.created_at) })),
    versions: versions.results.map((v) => ({ version: v.version, notes: v.notes, bytes: v.bytes, created_at: iso(v.created_at) })),
    feedback: feedback.results.map((f) => ({ id: f.id, kind: f.kind, text: f.text, created_at: iso(f.created_at), seen: f.seen_at !== null })),
  };
}

/** Starts a project, or with a `key` it already used, updates that one. */
export async function upsertProject(env: Env, b: Body) {
  const key = str(b.key, 'key', 64);
  if (key) {
    const cur = await env.DB.prepare('SELECT id FROM makerspace_projects WHERE key = ?').bind(key).first<{ id: string }>();
    if (cur) return { project: await patchProject(env, cur.id, b), created: false };
  }
  const f = fields(b, true);
  const now = Date.now();
  const id = newId('mk');
  await env.DB.prepare(
    `INSERT INTO makerspace_projects (id, key, title, tagline, description, symbol, color, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).bind(id, key, f.title!, f.tagline ?? null, f.description ?? null, f.symbol ?? null, f.color ?? null, f.status ?? 'building', now, now).run();
  return { project: await getProject(env, id), created: true };
}

export async function patchProject(env: Env, id: string, b: Body) {
  await row(env, id);
  const f = fields(b, false);
  const keys = Object.keys(f) as (keyof typeof f)[];
  if (keys.length) {
    await env.DB.prepare(`UPDATE makerspace_projects SET ${keys.map((k) => `${k} = ?`).join(', ')}, updated_at = ? WHERE id = ?`)
      .bind(...keys.map((k) => f[k] ?? null), Date.now(), id).run();
  }
  return getProject(env, id);
}

/** Ships a new version: one complete, self-contained HTML page. Older versions are kept (the last 20). */
export async function addVersion(env: Env, id: string, b: Body) {
  const cur = await row(env, id);
  if (typeof b.html !== 'string' || !b.html.trim()) throw new HttpError(400, 'html is required: one complete page with its scripts and styles inline');
  if (new TextEncoder().encode(b.html).length > MAX_PAGE_BYTES) throw new HttpError(413, 'A page can be at most 1.5 MB');
  const version = cur.version + 1;
  const now = Date.now();
  const notes = str(b.notes, 'notes', 1000);
  const res = await env.DB.batch([
    env.DB.prepare('UPDATE makerspace_projects SET version = ?, updated_at = ?, status = CASE WHEN status = \'idea\' THEN \'building\' ELSE status END WHERE id = ? AND version = ?')
      .bind(version, now, id, cur.version),
    env.DB.prepare('INSERT INTO makerspace_versions (project_id, version, html, notes, created_at) SELECT ?, ?, ?, ?, ? WHERE changes() = 1')
      .bind(id, version, b.html, notes, now),
    env.DB.prepare('DELETE FROM makerspace_versions WHERE project_id = ? AND version <= ?').bind(id, version - KEEP_VERSIONS),
  ]);
  if (!res[0].meta.changes) throw new HttpError(409, 'Another version was shipped at the same moment. Try again');
  if (notes) {
    await env.DB.prepare('INSERT INTO makerspace_journal (id, project_id, kind, text, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(newId('mkj'), id, 'milestone', `v${version}: ${notes}`, now).run();
  }
  return getProject(env, id);
}

export async function versionPage(env: Env, id: string, version: string | null) {
  const cur = await row(env, id);
  const v = version === null || version === 'latest' ? cur.version : Number(version);
  if (!Number.isInteger(v) || v < 1) throw new HttpError(404, 'Nothing to run yet');
  const r = await env.DB.prepare('SELECT version, html, notes, created_at FROM makerspace_versions WHERE project_id = ? AND version = ?').bind(id, v).first<{ version: number; html: string; notes: string | null; created_at: number }>();
  if (!r) throw new HttpError(404, 'That version is no longer kept');
  return { version: r.version, html: r.html, notes: r.notes, created_at: iso(r.created_at) };
}

export async function addJournal(env: Env, id: string, b: Body) {
  await row(env, id);
  const kind = oneOf(b.kind, 'kind', JOURNAL_KINDS, 'note');
  const text = requiredStr(b.text, 'text', 2000);
  const now = Date.now();
  await env.DB.batch([
    env.DB.prepare('INSERT INTO makerspace_journal (id, project_id, kind, text, created_at) VALUES (?, ?, ?, ?, ?)').bind(newId('mkj'), id, kind, text, now),
    env.DB.prepare('UPDATE makerspace_projects SET updated_at = ? WHERE id = ?').bind(now, id),
  ]);
  return getProject(env, id);
}

/** Your reaction: a heart, "keep going", or a note. The agent reads these to decide what to build next. */
export async function addFeedback(env: Env, id: string, b: Body) {
  await row(env, id);
  const kind = oneOf(b.kind, 'kind', FEEDBACK_KINDS, 'note');
  const text = kind === 'note' ? requiredStr(b.text, 'text', 1000) : plain(b.text, 'text', 1000);
  const fid = newId('mkf');
  await env.DB.prepare('INSERT INTO makerspace_feedback (id, project_id, kind, text, created_at) VALUES (?, ?, ?, ?, ?)').bind(fid, id, kind, text, Date.now()).run();
  return { id: fid, project_id: id, kind, text };
}

/** The agent has read the reactions on a project. */
export async function markFeedbackSeen(env: Env, id: string) {
  await row(env, id);
  await env.DB.prepare('UPDATE makerspace_feedback SET seen_at = ? WHERE project_id = ? AND seen_at IS NULL').bind(Date.now(), id).run();
  return getProject(env, id);
}

export async function deleteProject(env: Env, id: string) {
  await row(env, id);
  await env.DB.batch([
    env.DB.prepare('DELETE FROM makerspace_versions WHERE project_id = ?').bind(id),
    env.DB.prepare('DELETE FROM makerspace_journal WHERE project_id = ?').bind(id),
    env.DB.prepare('DELETE FROM makerspace_feedback WHERE project_id = ?').bind(id),
    env.DB.prepare('DELETE FROM makerspace_projects WHERE id = ?').bind(id),
  ]);
}
