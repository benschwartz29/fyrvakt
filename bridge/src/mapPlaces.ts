// Places on the Map tab: ones the user saved (Library, Gym…), where they parked, and pins the agent
// dropped ("the pharmacy that has your prescription"). The agent can read all of them and add its own.
import { newId } from './crypto';
import { Body, Env, HttpError, httpsUrl, iso, oneOf, plain, str, time } from './lib';
import { geocode } from './places';

const DAY = 86_400_000;
const MAX_PLACES = 150;
export const MAP_PLACE_KINDS = ['place', 'parking', 'pin'] as const;
type Kind = (typeof MAP_PLACE_KINDS)[number];
const COLORS = ['red', 'orange', 'yellow', 'green', 'mint', 'teal', 'cyan', 'blue', 'indigo', 'purple', 'pink', 'brown', 'gray'];

interface Row {
  id: string;
  key: string | null;
  source: 'user' | 'agent';
  kind: Kind;
  label: string;
  symbol: string | null;
  color: string | null;
  note: string | null;
  address: string | null;
  lat: number;
  lon: number;
  url: string | null;
  aliases: string | null;
  dismissed_at: number | null;
  expires_at: number | null;
  created_at: number;
  updated_at: number;
}

const out = (r: Row) => ({
  id: r.id,
  key: r.key,
  source: r.source,
  kind: r.kind,
  label: r.label,
  symbol: r.symbol,
  color: r.color,
  note: r.note,
  address: r.address,
  lat: r.lat,
  lon: r.lon,
  url: r.url,
  /** Other names it goes by, e.g. "lsc" so "LSC 121" and "LSC 250" both land here. */
  aliases: r.aliases ? (JSON.parse(r.aliases) as string[]) : [],
  expires_at: iso(r.expires_at),
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
});
export type MapPlace = ReturnType<typeof out>;

function num(v: unknown, field: string, limit: number): number | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'number' || !Number.isFinite(v) || Math.abs(v) > limit) throw new HttpError(400, `${field} must be a number between -${limit} and ${limit}`);
  return v;
}

function symbol(v: unknown): string | null {
  const s = str(v, 'symbol', 60);
  if (s && !/^[a-z0-9]+(\.[a-z0-9]+)*$/.test(s)) throw new HttpError(400, 'symbol must be an SF Symbol name like cup.and.saucer.fill');
  return s;
}

function color(v: unknown): string | null {
  const c = str(v, 'color', 20);
  if (!c) return null;
  if (/^#[0-9a-f]{6}$/i.test(c)) return c.toUpperCase();
  if (COLORS.includes(c.toLowerCase())) return c.toLowerCase();
  throw new HttpError(400, `color must be #RRGGBB or one of: ${COLORS.join(', ')}`);
}

/** Up to 8 lowercase names, each at most 60 characters. */
function aliases(v: unknown): string | null {
  if (v === undefined || v === null) return null;
  if (!Array.isArray(v) || v.length > 8) throw new HttpError(400, 'aliases must be a list of up to 8 names');
  // Each is cut to 60 characters rather than refused (a full street address is a fine name to match on).
  const list = [...new Set(v.map((a, i) => (plain(typeof a === 'string' ? a.slice(0, 60) : a, `aliases[${i}]`, 60) ?? '').toLowerCase()).filter(Boolean))];
  return list.length ? JSON.stringify(list) : null;
}

/** Pins and parking expire; a time in the past is refused, and nothing lasts more than 30 days. */
function expiry(v: unknown, env: Env, now: number): number | null {
  const t = time(v, 'expires_at', env.TIMEZONE || 'America/Chicago', true);
  if (t === null) return null;
  if (t <= now) throw new HttpError(400, 'expires_at must be in the future');
  if (t > now + 30 * DAY) throw new HttpError(400, 'expires_at can be at most 30 days away');
  return t;
}

/** Coordinates as sent, or found from the address (near home, so "Main St Library" stays local). */
async function locate(env: Env, b: Body, near: { lat: number; lon: number } | null): Promise<{ lat: number; lon: number; address: string | null }> {
  const address = plain(b.address, 'address', 200);
  const lat = num(b.lat, 'lat', 90);
  const lon = num(b.lon, 'lon', 180);
  if (lat !== null && lon !== null) return { lat, lon, address };
  if ((lat === null) !== (lon === null)) throw new HttpError(400, 'Send both lat and lon, or an address');
  if (!address) throw new HttpError(400, 'Send lat and lon, or an address');
  const g = (near ? await geocode(env, address, near) : null) ?? (await geocode(env, address));
  if (!g) throw new HttpError(404, "Couldn't find that address. Try adding the city, or send lat and lon.");
  return { lat: g.lat, lon: g.lon, address };
}

async function homeNear(env: Env): Promise<{ lat: number; lon: number } | null> {
  const raw = await env.DB.prepare("SELECT value FROM settings WHERE key = 'home'").first<string>('value');
  if (!raw) return null;
  try {
    const h = JSON.parse(raw) as { lat: number; lon: number };
    return { lat: h.lat, lon: h.lon };
  } catch {
    return null;
  }
}

async function getRow(env: Env, id: string): Promise<Row> {
  const r = await env.DB.prepare('SELECT * FROM map_places WHERE id = ?').bind(id).first<Row>();
  if (!r) throw new HttpError(404, 'Place not found');
  return r;
}

/** Everything still on the map (expired pins and parking are left out). */
export async function listMapPlaces(env: Env): Promise<MapPlace[]> {
  const { results } = await env.DB.prepare(
    `SELECT * FROM map_places WHERE dismissed_at IS NULL AND (expires_at IS NULL OR expires_at > ?)
     ORDER BY CASE kind WHEN 'parking' THEN 0 WHEN 'pin' THEN 1 ELSE 2 END, updated_at DESC LIMIT ?`,
  ).bind(Date.now(), MAX_PLACES).all<Row>();
  return results.map(out);
}

/**
 * Creates a place. The user can save places and parking; the agent can save places and drop pins.
 * Parking replaces the previous spot (there's only one car or scooter). An agent `key` makes it idempotent.
 */
export async function createMapPlace(env: Env, source: 'user' | 'agent', b: Body): Promise<{ place: MapPlace; updated: boolean }> {
  const now = Date.now();
  const kind = oneOf(b.kind, 'kind', MAP_PLACE_KINDS, source === 'agent' ? 'pin' : 'place');
  if (source === 'agent' && kind === 'parking') throw new HttpError(400, 'Only the user can save where they parked');
  if (source === 'user' && kind === 'pin') throw new HttpError(400, 'Save it as a place');
  const label = plain(b.label, 'label', 60) ?? (kind === 'parking' ? 'Parked here' : null);
  if (!label) throw new HttpError(400, 'label is required');
  const key = source === 'agent' ? str(b.key, 'key', 64) : null;
  if (key && !/^[A-Za-z0-9._:-]+$/.test(key)) throw new HttpError(400, 'key can only use letters, digits and . _ : -');
  const where = await locate(env, b, await homeNear(env));
  const fields = {
    label,
    symbol: symbol(b.symbol),
    color: color(b.color),
    note: plain(b.note, 'note', 140),
    url: httpsUrl(b.url, 'url'),
    aliases: aliases(b.aliases),
    // Parking is forgotten after two days unless a meter time says otherwise.
    expires_at: expiry(b.expires_at, env, now) ?? (kind === 'parking' ? now + 2 * DAY : kind === 'pin' ? now + 7 * DAY : null),
  };

  if (key) {
    const existing = await env.DB.prepare('SELECT * FROM map_places WHERE key = ?').bind(key).first<Row>();
    if (existing?.dismissed_at && b.revive !== true) {
      throw new HttpError(409, 'The user removed this pin or kept it as their own place. Post it again only if something new happened, with "revive": true.');
    }
    if (existing) {
      // Only while it's still the agent's pin under this key: if the user kept it a moment ago, look again.
      const res = await env.DB.prepare(
        `UPDATE map_places SET kind = ?, label = ?, symbol = ?, color = ?, note = ?, address = ?, lat = ?, lon = ?, url = ?, aliases = ?, expires_at = ?, dismissed_at = NULL, updated_at = ?
         WHERE id = ? AND key = ? AND source = 'agent'`,
      ).bind(kind, fields.label, fields.symbol, fields.color, fields.note, where.address, where.lat, where.lon, fields.url, fields.aliases, fields.expires_at, now, existing.id, key).run();
      if (!res.meta.changes) return createMapPlace(env, source, b);
      return { place: out(await getRow(env, existing.id)), updated: true };
    }
  }
  const { n } = (await env.DB.prepare('SELECT COUNT(*) AS n FROM map_places WHERE dismissed_at IS NULL AND (expires_at IS NULL OR expires_at > ?)').bind(now).first<{ n: number }>())!;
  if (n >= MAX_PLACES) throw new HttpError(409, `The map holds up to ${MAX_PLACES} places. Remove some first.`);
  const id = newId('mp');
  const stmts = [];
  if (kind === 'parking') stmts.push(env.DB.prepare("DELETE FROM map_places WHERE kind = 'parking'"));
  stmts.push(env.DB.prepare(
    `INSERT INTO map_places (id, key, source, kind, label, symbol, color, note, address, lat, lon, url, aliases, expires_at, created_at, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
  ).bind(id, key, source, kind, fields.label, fields.symbol, fields.color, fields.note, where.address, where.lat, where.lon, fields.url, fields.aliases, fields.expires_at, now, now));
  try {
    await env.DB.batch(stmts);
  } catch (e) {
    // Another post with the same key got in first: update that one instead.
    if (key && String(e).includes('UNIQUE')) return createMapPlace(env, source, b);
    throw e;
  }
  return { place: out(await getRow(env, id)), updated: false };
}

/** Changes a place. The agent can only change its own pins and places; the user can change anything. */
export async function updateMapPlace(env: Env, source: 'user' | 'agent', id: string, b: Body): Promise<MapPlace> {
  const cur = await getRow(env, id);
  if (source === 'agent' && cur.source !== 'agent') throw new HttpError(403, 'The user saved this place. You can read it but not change it.');
  if (source === 'agent' && cur.dismissed_at) throw new HttpError(409, 'The user removed this pin.');
  const now = Date.now();
  const sets: string[] = [];
  const vals: unknown[] = [];
  if ('label' in b) {
    const l = plain(b.label, 'label', 60);
    if (!l) throw new HttpError(400, 'label can’t be empty');
    sets.push('label = ?'), vals.push(l);
  }
  if ('symbol' in b) sets.push('symbol = ?'), vals.push(symbol(b.symbol));
  if ('color' in b) sets.push('color = ?'), vals.push(color(b.color));
  if ('note' in b) sets.push('note = ?'), vals.push(plain(b.note, 'note', 140));
  if ('url' in b) sets.push('url = ?'), vals.push(httpsUrl(b.url, 'url'));
  if ('aliases' in b) sets.push('aliases = ?'), vals.push(aliases(b.aliases));
  if ('expires_at' in b) sets.push('expires_at = ?'), vals.push(expiry(b.expires_at, env, now));
  if ('lat' in b || 'lon' in b || 'address' in b) {
    // New coordinates without a new address: the old address no longer describes the spot.
    const moved = 'lat' in b || 'lon' in b;
    const where = await locate(env, { lat: b.lat ?? null, lon: b.lon ?? null, address: 'address' in b ? b.address : moved ? null : cur.address }, await homeNear(env));
    sets.push('lat = ?, lon = ?, address = ?'), vals.push(where.lat, where.lon, where.address);
  }
  if (!sets.length) throw new HttpError(400, 'Nothing to change');
  await env.DB.prepare(`UPDATE map_places SET ${sets.join(', ')}, updated_at = ? WHERE id = ?`).bind(...vals, now, id).run();
  return out(await getRow(env, id));
}

/** Keeps a pin from Instinct as one of the user's own places (it stops expiring, and the agent can no longer change it). */
export async function keepMapPlace(env: Env, id: string): Promise<MapPlace> {
  const cur = await getRow(env, id);
  if (cur.kind === 'parking') throw new HttpError(400, 'Parking spots can’t be kept as places. Save it as a place instead.');
  const now = Date.now();
  const stmts = [env.DB.prepare("UPDATE map_places SET source = 'user', kind = 'place', key = NULL, expires_at = NULL, dismissed_at = NULL, updated_at = ? WHERE id = ?").bind(now, id)];
  if (cur.source === 'agent' && cur.key) {
    // Its key stays behind as a dismissed placeholder, so the agent re-posting it doesn't add a second copy.
    stmts.push(env.DB.prepare(
      `INSERT INTO map_places (id, key, source, kind, label, symbol, color, note, address, lat, lon, url, aliases, expires_at, dismissed_at, created_at, updated_at)
       SELECT ?, ?, 'agent', 'pin', label, symbol, color, note, address, lat, lon, url, aliases, NULL, ?, created_at, ? FROM map_places WHERE id = ?`,
    ).bind(newId('mp'), cur.key, now, now, id));
  }
  await env.DB.batch(stmts);
  return out(await getRow(env, id));
}

/** The user can remove anything on their map; the agent only what it added. */
export async function deleteMapPlace(env: Env, source: 'user' | 'agent', id: string): Promise<MapPlace> {
  const cur = await getRow(env, id);
  if (source === 'agent' && cur.source !== 'agent') throw new HttpError(403, 'The user saved this place. Only they can remove it.');
  if (source === 'user' && cur.source === 'agent' && cur.key) {
    // Remembered by its key, so the agent's next update doesn't bring it back.
    await env.DB.prepare('UPDATE map_places SET dismissed_at = ?, updated_at = ? WHERE id = ?').bind(Date.now(), Date.now(), id).run();
  } else {
    await env.DB.prepare('DELETE FROM map_places WHERE id = ?').bind(id).run();
  }
  return out(cur);
}

export function pruneMapPlaces(env: Env, now: number) {
  // Removed pins are remembered for 30 days whatever their expiry, so the agent can't bring one back sooner.
  return [env.DB.prepare(
    'DELETE FROM map_places WHERE (dismissed_at IS NULL AND expires_at IS NOT NULL AND expires_at < ?) OR (dismissed_at IS NOT NULL AND dismissed_at < ?)',
  ).bind(now - DAY, now - 30 * DAY)];
}
