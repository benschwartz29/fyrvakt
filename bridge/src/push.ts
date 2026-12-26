import { recordChange } from './changes';
import { base64url, hmacHex, newId } from './crypto';
import { Env } from './lib';
import { inQuietHours } from './data';
import { WebPushSubscription, isApplePushEndpoint, sendWebPush, webPushConfigured } from './webpush';

const enc = new TextEncoder();

// ---- Apple Push Notification service --------------------------------------

export function apnsConfigured(env: Env): boolean {
  return Boolean(env.APNS_KEY_P8 && env.APNS_KEY_ID && env.APNS_TEAM_ID && env.APNS_BUNDLE_ID);
}

let cachedJwt: { jwt: string; iat: number; kid: string } | null = null;

/** ES256 provider token; Apple wants it reused for 20–60 minutes, not minted per push. */
async function providerToken(env: Env): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedJwt && cachedJwt.kid === env.APNS_KEY_ID && now - cachedJwt.iat < 50 * 60) return cachedJwt.jwt;

  const pem = env.APNS_KEY_P8!.replace(/-----[^-]+-----/g, '').replace(/\s+/g, '');
  const der = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const header = base64url(enc.encode(JSON.stringify({ alg: 'ES256', kid: env.APNS_KEY_ID })));
  const claims = base64url(enc.encode(JSON.stringify({ iss: env.APNS_TEAM_ID, iat: now })));
  const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, enc.encode(`${header}.${claims}`));
  const jwt = `${header}.${claims}.${base64url(new Uint8Array(sig))}`;
  cachedJwt = { jwt, iat: now, kid: env.APNS_KEY_ID! };
  return jwt;
}

export interface PushMessage {
  title: string;
  body?: string | null;
  /** Groups notifications on the lock screen. */
  thread: 'updates' | 'todos' | 'actions' | 'asks';
  data: Record<string, unknown>;
  /** Urgent messages make a sound even during quiet hours. */
  urgent?: boolean;
}

/** Sends a notification to every paired device: Web Push (free) and/or APNs (native app). */
/**
 * Sends a notification to every paired device: Web Push (free) and/or APNs (native app).
 * During quiet hours, non-urgent messages are delivered silently. iPhone web apps can't be
 * made silent reliably, so for those they are held and sent as one summary when quiet hours end.
 */
export async function pushToDevices(env: Env, msg: PushMessage): Promise<number> {
  const quiet = !msg.urgent && (await inQuietHours(env));
  const fitted = fitMessage(msg);
  // Either channel can fail (bad APNs key, push service down) without blocking the other.
  const results = await Promise.allSettled([sendToWebSubscriptions(env, fitted, quiet ? 'quiet' : 'normal'), sendToApns(env, fitted, quiet)]);
  return results.reduce((n, r) => {
    if (r.status === 'rejected') console.error('push channel failed', r.reason);
    return n + (r.status === 'fulfilled' ? r.value : 0);
  }, 0);
}

/** Push payloads are capped around 4 KB, so long titles/bodies are shortened instead of silently rejected. */
function fitMessage(msg: PushMessage): PushMessage {
  const utf8 = new TextEncoder();
  const cut = (text: string, maxBytes: number) => {
    if (utf8.encode(text).length <= maxBytes) return text;
    let out = text;
    while (out && utf8.encode(out + '…').length > maxBytes) out = out.slice(0, Math.floor(out.length * 0.9));
    return out.trimEnd() + '…';
  };
  return { ...msg, title: cut(msg.title, 240), body: msg.body ? cut(msg.body, 1800) : msg.body };
}

const DIGEST_KEY = 'quiet_digest';

/** Called every minute: once quiet hours are over, deliver what was held for iPhone web apps. */
export async function flushQuietDigest(env: Env): Promise<number> {
  if (await inQuietHours(env)) return 0;
  // Take the held list and clear it in one step, so nothing added at the same moment is lost.
  const raw = await env.DB.prepare('DELETE FROM settings WHERE key = ? RETURNING value').bind(DIGEST_KEY).first<string>('value');
  if (!raw) return 0;
  let titles: string[] = [];
  try {
    titles = JSON.parse(raw);
  } catch {}
  if (!titles.length) return 0;
  const n = titles.length;
  return sendToWebSubscriptions(
    env,
    { title: `While it was quiet: ${n} notification${n === 1 ? '' : 's'}`, body: titles.slice(0, 3).join(' · ') + (n > 3 ? ' …' : ''), thread: 'updates', data: { digest: true } },
    'digest',
  );
}

async function holdForDigest(env: Env, title: string): Promise<void> {
  // Atomic append (two notifications held at the same moment can't overwrite each other).
  await env.DB.prepare(
    `INSERT INTO settings (key, value) VALUES (?, json_array(?))
     ON CONFLICT (key) DO UPDATE SET value = json_insert(CASE WHEN json_valid(value) THEN value ELSE '[]' END, '$[#]', ?)`,
  )
    .bind(DIGEST_KEY, title.slice(0, 80), title.slice(0, 80))
    .run();
}

async function sendToWebSubscriptions(env: Env, msg: PushMessage, mode: 'normal' | 'quiet' | 'digest'): Promise<number> {
  if (!webPushConfigured(env)) return 0;
  const { results: all } = await env.DB.prepare(
    `SELECT s.id, s.endpoint, s.p256dh, s.auth FROM push_subscriptions s
     JOIN devices d ON d.id = s.device_id WHERE d.revoked_at IS NULL`,
  ).all<WebPushSubscription>();
  // Quiet hours: hold iPhone messages for the morning summary; others get a silent notification.
  const isApple = (sub: WebPushSubscription) => isApplePushEndpoint(env, sub.endpoint);
  const results = mode === 'quiet' || mode === 'digest' ? all.filter((sub) => (mode === 'digest') === isApple(sub)) : all;
  if (mode === 'quiet' && all.some(isApple)) await holdForDigest(env, msg.title);
  if (!results.length) return 0;
  const origin = await env.DB.prepare("SELECT value FROM settings WHERE key = 'public_origin'").first<string>('value');
  const subject = env.VAPID_SUBJECT || (origin?.startsWith('https://') ? origin : 'https://workers.dev');
  const message = { title: msg.title, body: msg.body ?? '', tag: msg.thread, data: msg.data, silent: mode === 'quiet' };

  let sent = 0;
  await Promise.all(
    results.map(async (sub) => {
      try {
        const status = await sendWebPush(env, sub, message, subject);
        if (status >= 200 && status < 300) sent++;
        else if (status === 404 || status === 410) {
          await env.DB.prepare('DELETE FROM push_subscriptions WHERE id = ?').bind(sub.id).run();
        } else console.warn(`web push ${status} for ${sub.id}`);
      } catch (e) {
        console.warn(`web push failed for ${sub.id}: ${e}`);
      }
    }),
  );
  return sent;
}

async function sendToApns(env: Env, msg: PushMessage, quiet: boolean): Promise<number> {
  if (!apnsConfigured(env)) return 0;
  const { results } = await env.DB.prepare(
    'SELECT id, apns_token FROM devices WHERE revoked_at IS NULL AND apns_token IS NOT NULL',
  ).all<{ id: string; apns_token: string }>();
  if (!results.length) return 0;

  const minimal = env.PUSH_PREVIEWS === 'minimal';
  const alert = minimal ? { title: 'Instinct', body: 'You have a new update' } : { title: msg.title, body: msg.body ?? undefined };
  const payload = JSON.stringify({
    // No "sound" key = delivered silently (quiet hours).
    aps: { alert, ...(quiet ? {} : { sound: 'default' }), 'thread-id': msg.thread, 'mutable-content': 1 },
    ...msg.data,
  });
  const origin =
    env.APNS_ORIGIN_OVERRIDE ||
    (env.APNS_ENV === 'production' ? 'https://api.push.apple.com' : 'https://api.sandbox.push.apple.com');
  const jwt = await providerToken(env);

  let sent = 0;
  await Promise.all(
    results.map(async (d) => {
      try {
        const res = await fetch(`${origin}/3/device/${d.apns_token}`, {
          method: 'POST',
          headers: {
            authorization: `bearer ${jwt}`,
            'apns-topic': env.APNS_BUNDLE_ID!,
            'apns-push-type': 'alert',
            'apns-priority': '10',
            'content-type': 'application/json',
          },
          body: payload,
        });
        if (res.ok) {
          sent++;
          return;
        }
        const reason = ((await res.json().catch(() => ({}))) as { reason?: string }).reason ?? '';
        console.warn(`APNs ${res.status} ${reason} for device ${d.id}`);
        if (res.status === 410 || reason === 'BadDeviceToken' || reason === 'Unregistered') {
          await env.DB.prepare('UPDATE devices SET apns_token = NULL WHERE id = ?').bind(d.id).run();
        }
      } catch (e) {
        console.warn(`APNs request failed for device ${d.id}: ${e}`);
      }
    }),
  );
  return sent;
}

// ---- Signed webhooks back to the agent ------------------------------------

function webhookTarget(env: Env): string | null {
  if (!env.WEBHOOK_URL || !env.WEBHOOK_SECRET) return null;
  const u = new URL(env.WEBHOOK_URL);
  const local = u.hostname === 'localhost' || u.hostname === '127.0.0.1';
  if (u.protocol !== 'https:' && !(local && u.protocol === 'http:')) {
    console.warn('WEBHOOK_URL must be https; not sending events');
    return null;
  }
  return u.toString();
}

/**
 * Tells the agent something changed on the phone. Body is signed as
 * HMAC-SHA256(WEBHOOK_SECRET, `${timestamp}.${body}`) in X-Instinct-Signature.
 */
export async function emitEvent(env: Env, ctx: ExecutionContext, event: string, data: unknown): Promise<void> {
  // Saved to the changes feed first (same id as the webhook), so a missed webhook is never a lost change.
  const change = await recordChange(env, event, data).catch((e) => {
    console.error('change not recorded', event, e);
    return { id: newId('evt'), seq: 0 };
  });
  const target = webhookTarget(env);
  if (!target) return;
  const body = JSON.stringify({ id: change.id, cursor: String(change.seq), event, created_at: new Date().toISOString(), data });
  const ts = Math.floor(Date.now() / 1000).toString();
  const sig = await hmacHex(env.WEBHOOK_SECRET!, `${ts}.${body}`);
  const send = async () => {
    for (let attempt = 0; attempt < 3; attempt++) {
      try {
        const res = await fetch(target, {
          method: 'POST',
          headers: {
            'content-type': 'application/json',
            'user-agent': 'instinct-bridge/1',
            'x-instinct-event': event,
            'x-instinct-timestamp': ts,
            'x-instinct-signature': `sha256=${sig}`,
          },
          body,
        });
        // Done, or a client error that won't fix itself (except rate limiting / timeouts).
        if (res.ok || (res.status >= 400 && res.status < 500 && res.status !== 408 && res.status !== 429)) return;
      } catch (e) {
        console.warn(`webhook ${event} attempt ${attempt + 1} failed: ${e}`);
      }
      if (attempt < 2) await new Promise((r) => setTimeout(r, 500 * 2 ** attempt));
    }
  };
  ctx.waitUntil(send());
}
