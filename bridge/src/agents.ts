import { newId, randomToken, sha256Hex } from './crypto';
import { Body, Env, HttpError, iso, oneOf, requiredStr, str } from './lib';

// ---- Several agents on one bridge, and one feed of everything they do ----------------------------

export interface AgentRef { id: string | null; name: string; category: string; symbol: string | null; color: string | null }

/** The original key: your personal agent. It has no row, so it can never be revoked from the phone. */
export const PERSONAL = 'personal';
const COLORS = ['red', 'orange', 'yellow', 'green', 'mint', 'teal', 'cyan', 'blue', 'indigo', 'purple', 'pink', 'brown', 'gray'] as const;

interface AgentRow { id: string; name: string; category: string; symbol: string | null; color: string | null; created_at: number; last_seen_at: number | null }

export async function personalName(env: Env): Promise<string> {
  return (await env.DB.prepare("SELECT value FROM settings WHERE key = 'personal_agent_name'").first<{ value: string }>())?.value ?? 'Personal agent';
}

/** Which agent a key belongs to, or null if it belongs to none (or was revoked). */
export async function agentForKey(env: Env, token: string): Promise<string | null> {
  const row = await env.DB.prepare('SELECT id FROM agents WHERE key_hash = ? AND revoked_at IS NULL').bind(await sha256Hex(token)).first<{ id: string }>();
  if (!row) return null;
  await env.DB.prepare('UPDATE agents SET last_seen_at = ? WHERE id = ?').bind(Date.now(), row.id).run();
  return row.id;
}

export async function listAgents(env: Env) {
  const { results } = await env.DB.prepare('SELECT * FROM agents WHERE revoked_at IS NULL ORDER BY created_at').all<AgentRow>();
  const lastRead = (await env.DB.prepare("SELECT value FROM settings WHERE key = 'agent_last_read'").first<{ value: string }>())?.value;
  return [
    { id: PERSONAL, name: await personalName(env), category: 'personal', symbol: 'person.crop.circle.fill', color: null, personal: true,
      created_at: null, last_seen_at: iso(lastRead ? Number(lastRead) : null) },
    ...results.map((r) => ({ id: r.id, name: r.name, category: r.category, symbol: r.symbol, color: r.color, personal: false,
      created_at: iso(r.created_at), last_seen_at: iso(r.last_seen_at) })),
  ];
}

async function checkCategory(env: Env, v: unknown): Promise<string> {
  const id = requiredStr(v, 'category', 40);
  const row = await env.DB.prepare('SELECT id FROM agent_categories WHERE id = ?').bind(id).first();
  if (!row) throw new HttpError(400, 'No such category');
  return id;
}

function symbolField(v: unknown): string | null {
  const s = str(v, 'symbol', 60);
  if (s && !/^[a-z0-9]+(\.[a-z0-9]+)*$/.test(s)) throw new HttpError(400, 'symbol must be an SF Symbol name');
  return s;
}

/** Connects a new agent. Its key is shown once and only its hash is kept. */
export async function createAgent(env: Env, b: Body) {
  const count = (await env.DB.prepare('SELECT COUNT(*) AS n FROM agents WHERE revoked_at IS NULL').first<{ n: number }>())?.n ?? 0;
  if (count >= 30) throw new HttpError(409, 'You can connect up to 30 agents');
  const id = newId('agt');
  const key = `fyr_${randomToken(32)}`;
  await env.DB.prepare('INSERT INTO agents (id, name, category, symbol, color, key_hash, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind(id, requiredStr(b.name, 'name', 40), await checkCategory(env, b.category), symbolField(b.symbol),
      b.color == null ? null : oneOf(b.color, 'color', COLORS, 'blue'), await sha256Hex(key), Date.now())
    .run();
  return { agent: (await listAgents(env)).find((a) => a.id === id)!, key };
}

export async function updateAgent(env: Env, id: string, b: Body) {
  if (id === PERSONAL) {
    if ('name' in b) {
      await env.DB.prepare("INSERT INTO settings (key, value) VALUES ('personal_agent_name', ?) ON CONFLICT (key) DO UPDATE SET value = excluded.value")
        .bind(requiredStr(b.name, 'name', 40)).run();
    }
  } else {
    const cur = await env.DB.prepare('SELECT id FROM agents WHERE id = ? AND revoked_at IS NULL').bind(id).first();
    if (!cur) throw new HttpError(404, 'Agent not found');
    const sets: string[] = [], vals: unknown[] = [];
    if ('name' in b) sets.push('name = ?'), vals.push(requiredStr(b.name, 'name', 40));
    if ('category' in b) sets.push('category = ?'), vals.push(await checkCategory(env, b.category));
    if ('symbol' in b) sets.push('symbol = ?'), vals.push(symbolField(b.symbol));
    if ('color' in b) sets.push('color = ?'), vals.push(b.color == null ? null : oneOf(b.color, 'color', COLORS, 'blue'));
    if (sets.length) await env.DB.prepare(`UPDATE agents SET ${sets.join(', ')} WHERE id = ?`).bind(...vals, id).run();
  }
  return (await listAgents(env)).find((a) => a.id === id)!;
}

/** Disconnects an agent: its key stops working at once. What it made stays in the feed. */
export async function revokeAgent(env: Env, id: string) {
  if (id === PERSONAL) throw new HttpError(400, "Your personal agent uses the bridge's own key, which can't be removed from the phone");
  const res = await env.DB.prepare('UPDATE agents SET revoked_at = ? WHERE id = ? AND revoked_at IS NULL').bind(Date.now(), id).run();
  if (!res.meta.changes) throw new HttpError(404, 'Agent not found');
}

export async function listCategories(env: Env) {
  const { results } = await env.DB.prepare('SELECT * FROM agent_categories ORDER BY sort, name').all<{ id: string; name: string; symbol: string; preset: number }>();
  return results.map((c) => ({ id: c.id, name: c.name, symbol: c.symbol, preset: c.preset === 1 }));
}

export async function createCategory(env: Env, b: Body) {
  const name = requiredStr(b.name, 'name', 30);
  const id = `c_${name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '').slice(0, 30) || newId('c')}`;
  if (await env.DB.prepare('SELECT 1 FROM agent_categories WHERE id = ?').bind(id).first()) throw new HttpError(409, 'You already have a category with that name');
  await env.DB.prepare('INSERT INTO agent_categories (id, name, symbol, preset, sort) VALUES (?, ?, ?, 0, 100)')
    .bind(id, name, symbolField(b.symbol) ?? 'folder.fill').run();
  return (await listCategories(env)).find((c) => c.id === id)!;
}

export async function deleteCategory(env: Env, id: string) {
  const c = await env.DB.prepare('SELECT preset FROM agent_categories WHERE id = ?').bind(id).first<{ preset: number }>();
  if (!c) throw new HttpError(404, 'Category not found');
  if (c.preset === 1) throw new HttpError(400, "Preset categories can't be deleted");
  if (await env.DB.prepare('SELECT 1 FROM agents WHERE category = ? AND revoked_at IS NULL').bind(id).first()) {
    throw new HttpError(409, 'Move the agents in this category first');
  }
  await env.DB.prepare('DELETE FROM agent_categories WHERE id = ?').bind(id).run();
}

/** Records which agent made a row (only for agents other than your personal one). */
export async function tagAgent(env: Env, table: 'updates' | 'asks' | 'agent_activity' | 'projects' | 'live_activities' | 'makerspace_projects', id: string | undefined, agentId: string | null) {
  if (!id || !agentId) return;
  await env.DB.prepare(`UPDATE ${table} SET agent_id = ? WHERE id = ? AND agent_id IS NULL`).bind(agentId, id).run();
}

/**
 * Everything your agents did, newest first, in one list: updates, questions, status, projects, builds
 * and Live Activities. Filter by one agent or one category.
 */
export async function feed(env: Env, opts: { agent: string | null; category: string | null; limit: number }) {
  const agents = await listAgents(env);
  const byId = new Map(agents.map((a) => [a.id, a]));
  const wanted = (agentId: string | null) => {
    const a = byId.get(agentId ?? PERSONAL);
    if (!a) return false; // a disconnected agent's items stay out of filtered views but show in All
    if (opts.agent && a.id !== opts.agent) return false;
    if (opts.category && a.category !== opts.category) return false;
    return true;
  };
  const n = Math.min(opts.limit, 100);
  const [updates, asks, status, projects, builds, live] = await Promise.all([
    env.DB.prepare('SELECT id, title, body, priority, created_at, read_at, agent_id FROM updates WHERE dismissed_at IS NULL ORDER BY created_at DESC LIMIT ?').bind(n).all<Record<string, unknown>>(),
    env.DB.prepare("SELECT id, kind, title, body, state, created_at, agent_id FROM asks WHERE state IN ('pending', 'answered') ORDER BY created_at DESC LIMIT ?").bind(n).all<Record<string, unknown>>(),
    env.DB.prepare('SELECT id, state, label, detail, updated_at AS created_at, agent_id FROM agent_activity ORDER BY updated_at DESC LIMIT ?').bind(Math.min(n, 20)).all<Record<string, unknown>>(),
    env.DB.prepare('SELECT id, title, state, next_step, updated_at AS created_at, agent_id FROM projects ORDER BY updated_at DESC LIMIT ?').bind(n).all<Record<string, unknown>>(),
    env.DB.prepare('SELECT v.project_id AS id, v.version, v.notes, v.created_at, p.title, p.agent_id FROM makerspace_versions v JOIN makerspace_projects p ON p.id = v.project_id ORDER BY v.created_at DESC LIMIT ?').bind(n).all<Record<string, unknown>>(),
    env.DB.prepare('SELECT id, title, status, state, created_at, agent_id FROM live_activities ORDER BY created_at DESC LIMIT ?').bind(n).all<Record<string, unknown>>(),
  ]);
  type Item = { type: string; id: string; title: string; detail: string | null; at: number; agent_id: string | null; needs_you?: boolean; extra?: Record<string, unknown> };
  const items: Item[] = [
    ...updates.results.map((r) => ({ type: 'update', id: String(r.id), title: String(r.title), detail: (r.body as string) ?? null, at: Number(r.created_at), agent_id: r.agent_id as string | null, extra: { priority: r.priority, read: r.read_at !== null } })),
    ...asks.results.map((r) => ({ type: 'ask', id: String(r.id), title: String(r.title), detail: (r.body as string) ?? null, at: Number(r.created_at), agent_id: r.agent_id as string | null, needs_you: r.state === 'pending', extra: { kind: r.kind, state: r.state } })),
    ...status.results.map((r) => ({ type: 'status', id: String(r.id), title: String(r.label), detail: (r.detail as string) ?? null, at: Number(r.created_at), agent_id: r.agent_id as string | null, extra: { state: r.state } })),
    ...projects.results.map((r) => ({ type: 'project', id: String(r.id), title: String(r.title), detail: (r.next_step as string) ?? null, at: Number(r.created_at), agent_id: r.agent_id as string | null, needs_you: r.state === 'needs_you', extra: { state: r.state } })),
    ...builds.results.map((r) => ({ type: 'build', id: String(r.id), title: `${r.title} v${r.version}`, detail: (r.notes as string) ?? null, at: Number(r.created_at), agent_id: r.agent_id as string | null, extra: { version: r.version } })),
    ...live.results.map((r) => ({ type: 'live', id: String(r.id), title: String(r.title), detail: (r.status as string) ?? null, at: Number(r.created_at), agent_id: r.agent_id as string | null, extra: { state: r.state } })),
  ];
  const shown = items.filter((i) => (opts.agent || opts.category ? wanted(i.agent_id) : true)).sort((a, b) => b.at - a.at).slice(0, n);
  const ref = (id: string | null): AgentRef => {
    const a = byId.get(id ?? PERSONAL);
    return a ? { id: a.id, name: a.name, category: a.category, symbol: a.symbol, color: a.color } : { id, name: 'Disconnected agent', category: 'personal', symbol: 'person.crop.circle.badge.xmark', color: 'gray' };
  };
  return {
    items: shown.map((i) => ({ type: i.type, id: i.id, title: i.title, detail: i.detail, at: iso(i.at), needs_you: i.needs_you ?? false, agent: ref(i.agent_id), ...i.extra })),
    agents,
  };
}
