export interface Env {
  DB: D1Database;
  /** The web app files in public/. */
  ASSETS?: Fetcher;
  AGENT_API_KEY: string;
  ADMIN_SECRET: string;
  AGENT_SIGNING_SECRET?: string;
  WEBHOOK_URL?: string;
  WEBHOOK_SECRET?: string;
  APNS_KEY_P8?: string;
  APNS_KEY_ID?: string;
  APNS_TEAM_ID?: string;
  APNS_BUNDLE_ID?: string;
  APNS_ENV?: string;
  /** Test hook: send pushes to this origin instead of Apple. Never set in production. */
  APNS_ORIGIN_OVERRIDE?: string;
  PUSH_PREVIEWS?: string;
  TIMEZONE?: string;
  VAPID_PUBLIC_KEY?: string;
  VAPID_PRIVATE_KEY?: string;
  /** "mailto:you@example.com" or your https URL; sent to push services as a contact. */
  VAPID_SUBJECT?: string;
  /** Test hook: also accept push endpoints on this origin. Never set in production. */
  PUSH_ENDPOINT_OVERRIDE_ORIGIN?: string;
  /** Test hooks for the free OpenStreetMap services. */
  OVERPASS_URL?: string;
  NOMINATIM_URL?: string;
  OPEN_METEO_URL?: string;
  CTA_ALERTS_URL?: string;
  CAPMETRO_TRIP_UPDATES_URL?: string;
}

export class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

const HEADERS = {
  'content-type': 'application/json; charset=utf-8',
  'cache-control': 'no-store',
  'x-content-type-options': 'nosniff',
  'strict-transport-security': 'max-age=63072000; includeSubDomains',
  'referrer-policy': 'no-referrer',
  'content-security-policy': "default-src 'none'; frame-ancestors 'none'",
};

export function json(data: unknown, status = 200, extra: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(data), { status, headers: { ...HEADERS, ...extra } });
}

const MAX_BODY = 64 * 1024;

export type Body = Record<string, unknown>;

export async function readBody(req: Request, max = MAX_BODY): Promise<{ raw: string; data: Body }> {
  if (Number(req.headers.get('content-length') ?? 0) > max) {
    // Close the upload cleanly: answering without touching it can break the connection for the next request.
    await req.body?.cancel().catch(() => {});
    throw new HttpError(413, 'Body too large');
  }
  // Count bytes while reading so a body without Content-Length can't be streamed in unbounded.
  let raw = '';
  if (req.body) {
    const reader = req.body.getReader();
    const decoder = new TextDecoder();
    let size = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > max) {
        await reader.cancel().catch(() => {});
        throw new HttpError(413, 'Body too large');
      }
      raw += decoder.decode(value, { stream: true });
    }
    raw += decoder.decode();
  }
  if (!raw.trim()) return { raw, data: {} };
  let data: unknown;
  try {
    data = JSON.parse(raw);
  } catch {
    throw new HttpError(400, 'Body is not valid JSON');
  }
  if (typeof data !== 'object' || data === null || Array.isArray(data)) {
    throw new HttpError(400, 'Body must be a JSON object');
  }
  return { raw, data: data as Body };
}

// ---- validation -----------------------------------------------------------

export function str(v: unknown, field: string, max = 500): string | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'string') throw new HttpError(400, `${field} must be a string`);
  const s = v.trim();
  if (s.length > max) throw new HttpError(400, `${field} must be at most ${max} characters`);
  return s || null;
}

export function requiredStr(v: unknown, field: string, max = 500): string {
  const s = str(v, field, max);
  if (!s) throw new HttpError(400, `${field} is required`);
  return s;
}

export function oneOf<T extends string>(v: unknown, field: string, options: readonly T[], fallback: T): T {
  if (v === undefined || v === null) return fallback;
  if (typeof v !== 'string' || !options.includes(v as T)) {
    throw new HttpError(400, `${field} must be one of: ${options.join(', ')}`);
  }
  return v as T;
}

const ISO = /^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?(Z|[+-]\d{2}:?\d{2})?)?$/i;

/** Offset (ms) of `tz` from UTC at the instant `utcMs`. */
function tzOffset(utcMs: number, tz: string): number {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit',
  }).formatToParts(new Date(utcMs));
  const n = (t: string) => Number(parts.find((p) => p.type === t)!.value);
  return Date.UTC(n('year'), n('month') - 1, n('day'), n('hour'), n('minute'), n('second')) - Math.floor(utcMs / 1000) * 1000;
}

/**
 * Wall-clock time in `tz` → epoch ms. Around daylight-saving changes:
 * a repeated time (fall back) means the first one; a time that doesn't exist
 * (spring forward, e.g. 2:30 AM) moves forward by the gap (→ 3:30 AM), like calendars do.
 */
export function zonedToUtc(y: number, mo: number, d: number, h: number, mi: number, s: number, tz: string): number {
  const wall = Date.UTC(y, mo - 1, d, h, mi, s);
  const offBefore = tzOffset(wall - 12 * 3600_000, tz);
  const offAfter = tzOffset(wall + 12 * 3600_000, tz);
  const candidates = [...new Set([wall - offBefore, wall - offAfter])].filter((c) => c + tzOffset(c, tz) === wall);
  if (candidates.length) return Math.min(...candidates);
  return wall - offBefore; // in the gap
}

const daysIn = (y: number, mo: number) => new Date(Date.UTC(y, mo, 0)).getUTCDate();

/**
 * ISO 8601 timestamp → epoch ms. Times with an offset ("…-05:00" or "…Z") are exact.
 * Times without one are read as wall-clock time in `tz` (America/Chicago by default),
 * and a bare date means that day (end of day when `endOfDay` is set, e.g. deadlines).
 * Impossible values (Feb 31, 25:00, 10:99) and non-ISO text ("March 5") are rejected.
 */
export function time(v: unknown, field: string, tz = 'America/Chicago', endOfDay = false): number | null {
  if (v === undefined || v === null || v === '') return null;
  const bad = () => new HttpError(400, `${field} must be an ISO 8601 date-time like 2026-10-16T17:00:00-05:00`);
  if (typeof v !== 'string') throw bad();
  const m = ISO.exec(v.trim());
  if (!m) throw bad();
  const [, ys, mos, ds, hs, mis, ss, frac, off] = m;
  const [y, mo, d] = [Number(ys), Number(mos), Number(ds)];
  if (mo < 1 || mo > 12 || d < 1 || d > daysIn(y, mo)) throw bad();
  const dateOnly = hs === undefined;
  const h = dateOnly ? (endOfDay ? 23 : 0) : Number(hs);
  const mi = dateOnly ? (endOfDay ? 59 : 0) : Number(mis);
  const sec = ss ? Number(ss) : 0;
  if (h > 23 || mi > 59 || sec > 59) throw bad();
  const ms = frac ? Math.round(Number(`0.${frac}`) * 1000) : 0;
  if (off) {
    let offMin = 0;
    if (off.toUpperCase() !== 'Z') {
      const sign = off[0] === '-' ? -1 : 1;
      const digits = off.slice(1).replace(':', '');
      const oh = Number(digits.slice(0, 2)), om = Number(digits.slice(2));
      if (oh > 18 || om > 59) throw bad();
      offMin = sign * (oh * 60 + om);
    }
    return Date.UTC(y, mo - 1, d, h, mi, sec, ms) - offMin * 60_000;
  }
  return zonedToUtc(y, mo, d, h, mi, sec, tz) + ms;
}

/** Minutes since local midnight in `tz`. */
export function localMinutes(tz: string, now = Date.now()): number {
  const parts = new Intl.DateTimeFormat('en-US', { timeZone: tz, hourCycle: 'h23', hour: '2-digit', minute: '2-digit' }).formatToParts(new Date(now));
  const n = (t: string) => Number(parts.find((p) => p.type === t)!.value);
  return n('hour') * 60 + n('minute');
}

/** Single-line plain text: control characters and newlines collapsed to spaces, bidi overrides removed. */
export function plain(v: unknown, field: string, max: number): string | null {
  const s = str(v, field, max * 2);
  if (s === null) return null;
  const clean = s
    .replace(/[\u202a-\u202e\u2066-\u2069]/g, '') // bidi embedding/override/isolate controls (no stray spaces)
    .replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, ' ') // C0, DEL, C1 (incl. NEL U+0085), line/paragraph separators
    .replace(/\s+/g, ' ')
    .trim();
  if (clean.length > max) throw new HttpError(400, `${field} must be at most ${max} characters`);
  return clean || null;
}

export function bool(v: unknown, field: string, fallback: boolean): boolean {
  if (v === undefined || v === null) return fallback;
  if (typeof v !== 'boolean') throw new HttpError(400, `${field} must be true or false`);
  return v;
}

export function httpsUrl(v: unknown, field: string): string | null {
  const s = str(v, field, 2000);
  if (!s) return null;
  let u: URL;
  try {
    u = new URL(s);
  } catch {
    throw new HttpError(400, `${field} must be a URL`);
  }
  if (u.protocol !== 'https:') throw new HttpError(400, `${field} must be an https URL`);
  return u.toString();
}

export function isoDate(v: unknown, field: string): string | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(v)) {
    throw new HttpError(400, `${field} must look like YYYY-MM-DD`);
  }
  // Shape alone lets 2026-02-31 through; it would be stored and never match a real day.
  const [y, mo, d] = v.split('-').map(Number);
  if (mo < 1 || mo > 12 || d < 1 || d > daysIn(y, mo)) throw new HttpError(400, `${field} is not a real calendar date`);
  return v;
}

export const DEFAULT_TZ = 'America/Chicago';

export function todayIn(timeZone: string | undefined, now = Date.now()): string {
  // en-CA formats as YYYY-MM-DD.
  return new Intl.DateTimeFormat('en-CA', { timeZone: timeZone || DEFAULT_TZ }).format(new Date(now));
}

export const iso = (ms: unknown) => (typeof ms === 'number' ? new Date(ms).toISOString() : null);

export const PRIORITIES = ['low', 'normal', 'high', 'urgent'] as const;
export type Priority = (typeof PRIORITIES)[number];
