import { hmacHex, safeEqual, sha256Hex } from './crypto';
import { Env, HttpError } from './lib';
import { agentForKey } from './agents';

const SIGNATURE_WINDOW_S = 300;

export function bearer(req: Request): string | null {
  const h = req.headers.get('authorization') ?? '';
  const m = /^Bearer\s+(\S+)$/i.exec(h);
  return m ? m[1] : null;
}

const unauthorized = () => new HttpError(401, 'Unauthorized');

export async function requireAdmin(req: Request, env: Env): Promise<void> {
  const token = bearer(req);
  if (!env.ADMIN_SECRET || !token || !(await safeEqual(token, env.ADMIN_SECRET))) throw unauthorized();
}

/**
 * The agent authenticates with its API key. If AGENT_SIGNING_SECRET is set, every
 * request must also carry an HMAC-SHA256 signature of `${timestamp}.${body}` that is
 * less than 5 minutes old and has not been seen before (replay protection).
 */
export async function requireAgent(req: Request, env: Env, rawBody: string): Promise<string | null> {
  const token = bearer(req);
  if (!token) throw unauthorized();
  // The bridge's own key is your personal agent (null). Other agents have keys of their own.
  const personal = !!env.AGENT_API_KEY && (await safeEqual(token, env.AGENT_API_KEY));
  const agentId = personal ? null : await agentForKey(env, token);
  if (!personal && !agentId) throw unauthorized();
  if (!env.AGENT_SIGNING_SECRET || !personal) return agentId;

  const ts = req.headers.get('x-instinct-timestamp') ?? '';
  const sig = (req.headers.get('x-instinct-signature') ?? '').replace(/^sha256=/, '');
  const now = Math.floor(Date.now() / 1000);
  if (!/^\d+$/.test(ts) || Math.abs(now - Number(ts)) > SIGNATURE_WINDOW_S) {
    throw new HttpError(401, 'Missing or stale request signature');
  }
  const url = new URL(req.url);
  // Optional nonce (recommended) lets identical requests in the same second each be unique.
  const nonce = req.headers.get('x-instinct-nonce');
  if (nonce !== null && !/^[A-Za-z0-9_-]{8,64}$/.test(nonce)) throw new HttpError(401, 'Bad request nonce');
  // Sign method + path too, so a signed body can't be replayed against another endpoint.
  const signed = `${ts}.${nonce !== null ? `${nonce}.` : ''}${req.method}.${url.pathname}${url.search}.${rawBody}`;
  const expected = await hmacHex(env.AGENT_SIGNING_SECRET, signed);
  if (!(await safeEqual(sig, expected))) throw new HttpError(401, 'Bad request signature');

  const res = await env.DB.prepare('INSERT INTO seen_signatures (signature, expires_at) VALUES (?, ?) ON CONFLICT DO NOTHING')
    .bind(expected, (now + SIGNATURE_WINDOW_S * 2) * 1000)
    .run();
  if (!res.meta.changes) throw new HttpError(401, 'Request was already used');
  return null;
}

export interface Device {
  id: string;
  name: string;
  last_seen_at: number | null;
  /** Set when the web app authenticated with its cookie and the cookie should be renewed. */
  renewCookie?: string;
}

/** __Host- means: only set by this exact host over HTTPS, so no sibling subdomain can plant it. */
export const DEVICE_COOKIE = '__Host-instinct_device';
const LEGACY_COOKIE = 'instinct_device';

/** HttpOnly so page scripts can never read the token; SameSite=Strict so other sites can't send it. */
export function deviceCookie(token: string, maxAgeSeconds = 400 * 86400): string {
  return `${DEVICE_COOKIE}=${token}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${maxAgeSeconds}`;
}

function cookieToken(req: Request): { token: string; legacy: boolean } | null {
  let legacy: string | null = null;
  for (const part of (req.headers.get('cookie') ?? '').split(';')) {
    const [k, ...v] = part.trim().split('=');
    if (k === DEVICE_COOKIE && v.join('=')) return { token: v.join('='), legacy: false };
    if (k === LEGACY_COOKIE && v.join('=')) legacy = v.join('=');
  }
  return legacy ? { token: legacy, legacy: true } : null;
}

/** Clears the pre-__Host- cookie name after switching. */
export const legacyCookieClear = `${LEGACY_COOKIE}=; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=0`;

/** The native app sends `Authorization: Bearer`; the web app uses its cookie. */
export async function requireDevice(req: Request, env: Env): Promise<Device> {
  let token = bearer(req);
  const viaCookie = !token;
  let legacy = false;
  if (viaCookie) {
    const c = cookieToken(req);
    token = c?.token ?? null;
    legacy = c?.legacy ?? false;
    if (token && req.method !== 'GET' && req.method !== 'HEAD') assertSameOrigin(req);
  }
  if (!token || token.length > 200) throw unauthorized();
  const device = await env.DB.prepare('SELECT id, name, last_seen_at FROM devices WHERE token_hash = ? AND revoked_at IS NULL')
    .bind(await sha256Hex(token))
    .first<Device>();
  if (!device) throw unauthorized();
  const now = Date.now();
  if (!device.last_seen_at || now - device.last_seen_at > 5 * 60_000) {
    await env.DB.prepare('UPDATE devices SET last_seen_at = ? WHERE id = ?').bind(now, device.id).run();
    if (viaCookie) device.renewCookie = token;
  }
  if (legacy) device.renewCookie = token; // move to the __Host- cookie right away
  return device;
}

/** CSRF guard for cookie-authenticated writes: must come from our own page via fetch(). */
export function assertSameOrigin(req: Request): void {
  const origin = req.headers.get('origin');
  if (origin !== new URL(req.url).origin || req.headers.get('x-instinct-client') !== 'web') {
    throw new HttpError(403, 'Cross-site request blocked');
  }
}
