// Standard Web Push (RFC 8030/8291/8292): free push notifications for the Home Screen
// web app on iPhone (iOS 16.4+), Android and desktop. Payloads are end-to-end encrypted
// to the phone's own keys, so Apple/Google relay them without being able to read them.
import { base64url } from './crypto';
import { Env } from './lib';

const enc = new TextEncoder();

export function b64urlDecode(s: string): Uint8Array {
  const b64 = s.replace(/-/g, '+').replace(/_/g, '/');
  return Uint8Array.from(atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4)), (c) => c.charCodeAt(0));
}

function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let i = 0;
  for (const p of parts) {
    out.set(p, i);
    i += p.length;
  }
  return out;
}

async function hkdf(salt: Uint8Array, ikm: Uint8Array, info: Uint8Array, bytes: number): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey('raw', ikm, 'HKDF', false, ['deriveBits']);
  return new Uint8Array(await crypto.subtle.deriveBits({ name: 'HKDF', hash: 'SHA-256', salt, info }, key, bytes * 8));
}

/** RFC 8291 "aes128gcm" encryption of one push message to a subscription's keys. */
export async function encryptPayload(payload: Uint8Array, p256dh: string, auth: string): Promise<Uint8Array> {
  const uaPublic = b64urlDecode(p256dh);
  const authSecret = b64urlDecode(auth);
  if (uaPublic.length !== 65 || authSecret.length !== 16) throw new Error('bad subscription keys');

  const uaKey = await crypto.subtle.importKey('raw', uaPublic, { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const local = (await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits'])) as CryptoKeyPair;
  const asPublic = new Uint8Array((await crypto.subtle.exportKey('raw', local.publicKey)) as ArrayBuffer);
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  const shared = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: uaKey } as any, local.privateKey, 256));

  const ikm = await hkdf(authSecret, shared, concat(enc.encode('WebPush: info\0'), uaPublic, asPublic), 32);
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const cek = await hkdf(salt, ikm, enc.encode('Content-Encoding: aes128gcm\0'), 16);
  const nonce = await hkdf(salt, ikm, enc.encode('Content-Encoding: nonce\0'), 12);
  const aes = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt']);
  // Single record: plaintext followed by the 0x02 "last record" delimiter.
  const ciphertext = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, aes, concat(payload, new Uint8Array([2]))));

  const header = new Uint8Array(16 + 4 + 1 + 65);
  header.set(salt, 0);
  new DataView(header.buffer).setUint32(16, 4096);
  header[20] = 65;
  header.set(asPublic, 21);
  return concat(header, ciphertext);
}

const jwtCache = new Map<string, { jwt: string; exp: number }>();
let vapidKey: { pem: string; key: CryptoKey } | null = null;

/** RFC 8292 VAPID: proves to the push service that this bridge owns the subscription. */
async function vapidHeader(env: Env, endpoint: string, subject: string): Promise<string> {
  const aud = new URL(endpoint).origin;
  const now = Math.floor(Date.now() / 1000);
  const cached = jwtCache.get(aud);
  if (!cached || cached.exp - now < 3600) {
    if (!vapidKey || vapidKey.pem !== env.VAPID_PRIVATE_KEY) {
      const der = b64urlDecode(env.VAPID_PRIVATE_KEY!.replace(/\s+/g, ''));
      const key = await crypto.subtle.importKey('pkcs8', der, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
      vapidKey = { pem: env.VAPID_PRIVATE_KEY!, key };
    }
    const exp = now + 12 * 3600;
    const header = base64url(enc.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' })));
    const claims = base64url(enc.encode(JSON.stringify({ aud, exp, sub: subject })));
    const sig = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, vapidKey.key, enc.encode(`${header}.${claims}`));
    jwtCache.set(aud, { jwt: `${header}.${claims}.${base64url(new Uint8Array(sig))}`, exp });
  }
  return `vapid t=${jwtCache.get(aud)!.jwt}, k=${env.VAPID_PUBLIC_KEY}`;
}

export function webPushConfigured(env: Env): boolean {
  return Boolean(env.VAPID_PUBLIC_KEY && env.VAPID_PRIVATE_KEY);
}

// Only real push services, so a subscription can't be used to make the bridge call arbitrary URLs.
const PUSH_HOSTS = [/\.push\.apple\.com$/, /^fcm\.googleapis\.com$/, /\.push\.services\.mozilla\.com$/, /\.notify\.windows\.com$/];

export function isAllowedEndpoint(env: Env, endpoint: string): boolean {
  let u: URL;
  try {
    u = new URL(endpoint);
  } catch {
    return false;
  }
  if (env.PUSH_ENDPOINT_OVERRIDE_ORIGIN && u.origin === env.PUSH_ENDPOINT_OVERRIDE_ORIGIN) return true;
  return u.protocol === 'https:' && PUSH_HOSTS.some((re) => re.test(u.hostname));
}

/** Apple's web push service (iPhone/iPad/Mac Safari). Test hook: paths under /apple/ on the override origin. */
export function isApplePushEndpoint(env: Env, endpoint: string): boolean {
  const u = new URL(endpoint);
  if (env.PUSH_ENDPOINT_OVERRIDE_ORIGIN && u.origin === env.PUSH_ENDPOINT_OVERRIDE_ORIGIN) return u.pathname.startsWith('/apple/');
  return /(^|\.)push\.apple\.com$/.test(u.hostname);
}

export interface WebPushSubscription {
  id: string;
  endpoint: string;
  p256dh: string;
  auth: string;
}

/** Returns the push service's HTTP status (201 = accepted, 404/410 = subscription is gone). */
export async function sendWebPush(env: Env, sub: WebPushSubscription, message: object, subject: string): Promise<number> {
  const body = await encryptPayload(enc.encode(JSON.stringify(message)), sub.p256dh, sub.auth);
  const res = await fetch(sub.endpoint, {
    method: 'POST',
    headers: {
      authorization: await vapidHeader(env, sub.endpoint, subject),
      'content-encoding': 'aes128gcm',
      'content-type': 'application/octet-stream',
      ttl: '86400',
      urgency: 'high',
    },
    body,
  });
  return res.status;
}
