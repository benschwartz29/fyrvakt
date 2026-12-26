// Service worker: shows push notifications and keeps the app shell available offline.
const CACHE = 'instinct-shell-v4';
const SHELL = ['/', '/app.js', '/app.css', '/manifest.webmanifest', '/icon-180.png', '/icon-192.png', '/vendor/leaflet.js', '/vendor/leaflet.css'];
const NETWORK_TIMEOUT_MS = 3000;

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

/** Network first (so updates show up immediately), but don't wait forever on a weak signal. */
async function networkFirst(request, cacheKey) {
  const cache = await caches.open(CACHE);
  const network = fetch(request).then((res) => {
    if (res.ok && res.type === 'basic') cache.put(cacheKey, res.clone()).catch(() => {});
    return res;
  });
  const timeout = new Promise((resolve) => setTimeout(resolve, NETWORK_TIMEOUT_MS, null));
  try {
    const first = await Promise.race([network, timeout]);
    if (first) return first;
  } catch {}
  const cached = await cache.match(cacheKey);
  if (cached) {
    network.catch(() => {}); // let it finish in the background and refresh the cache
    return cached;
  }
  return network; // nothing saved yet: keep waiting for the network
}

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== 'GET' || url.origin !== self.location.origin) return;
  // API responses are private and live: never cache them.
  if (/^\/(v1|agent|admin)\//.test(url.pathname)) return;
  if (event.request.mode === 'navigate') {
    // Every page (including /?tab=…) is the same app shell: store it once under "/".
    event.respondWith(networkFirst(event.request, '/'));
    return;
  }
  // Other files: only ever answer with that same file, never a different page.
  event.respondWith(networkFirst(event.request, url.pathname));
});

async function tellClients(message) {
  const clients = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
  for (const c of clients) c.postMessage(message);
  return clients;
}

self.addEventListener('push', (event) => {
  let msg = null;
  try {
    if (event.data) msg = event.data.json();
  } catch {}
  // iOS can drop push permission for pushes that show nothing, so always show something.
  if (!msg || typeof msg !== 'object') msg = { title: 'Instinct', body: 'You have a new update' };
  const data = msg.data && typeof msg.data === 'object' ? msg.data : {};
  event.waitUntil(
    Promise.all([
      self.registration.showNotification(typeof msg.title === 'string' && msg.title ? msg.title : 'Instinct', {
        body: typeof msg.body === 'string' ? msg.body : '',
        icon: '/icon-192.png',
        badge: '/icon-192.png',
        tag: data.todo_id ? `todo-${data.todo_id}` : data.update_id ? `update-${data.update_id}` : data.action_id ? `action-${data.action_id}` : undefined,
        // Quiet hours: non-urgent notifications arrive without sound where the platform allows it.
        silent: Boolean(msg.silent),
        data,
      }),
      tellClients({ type: 'refresh' }),
    ]),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const data = event.notification.data || {};
  const tab = data.todo_id ? 'todos' : 'today';
  // Hand off to the Instinct iPhone app (instinct-widgets://). The web app stays open behind it if it isn't installed.
  const native = data.ask_id ? `ask/${encodeURIComponent(data.ask_id)}` : data.todo_id ? 'deadlines' : 'today';
  event.waitUntil(
    tellClients({ type: 'open', tab, native }).then((clients) => {
      if (clients.length) return clients[0].focus();
      return self.clients.openWindow(`/?tab=${tab}&native=${encodeURIComponent(native)}`);
    }),
  );
});
