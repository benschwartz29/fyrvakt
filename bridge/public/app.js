// Instinct web app: installs to the iPhone Home Screen, no App Store or developer account.
// All content is built with DOM APIs (never innerHTML), so agent text can't inject markup,
// and styles are set through the CSSOM so the strict CSP (no inline styles) holds.
'use strict';

// ---------------------------------------------------------------- helpers

function h(tag, props, ...children) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v == null || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k in el && typeof v !== 'string') el[k] = v;
    else el.setAttribute(k, v === true ? '' : String(v));
  }
  for (const c of children.flat(Infinity)) {
    if (c == null || c === false) continue;
    el.append(c instanceof Node ? c : document.createTextNode(String(c)));
  }
  return el;
}

const css = (el, styles) => (Object.assign(el.style, styles), el);

const ICONS = {
  sun: 'M12 4V2M12 22v-2M4.9 4.9 3.5 3.5M20.5 20.5l-1.4-1.4M4 12H2M22 12h-2M4.9 19.1l-1.4 1.4M20.5 3.5l-1.4 1.4M12 7a5 5 0 1 0 0 10 5 5 0 0 0 0-10Z',
  list: 'M10 6h11M10 12h11M10 18h11M3 6l1.5 1.5L7 5M3 12l1.5 1.5L7 11M3 18l1.5 1.5L7 17',
  sliders: 'M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6',
  plus: 'M12 5v14M5 12h14',
  check: 'M5 12.5l4.5 4.5L19 7',
  clock: 'M12 7v5l3 2M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z',
  flag: 'M5 21V4M5 4h11l-2 4 2 4H5',
  sparkles: 'M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8L12 3ZM19 15l.8 2.2L22 18l-2.2.8L19 21l-.8-2.2L16 18l2.2-.8L19 15Z',
  pin: 'M12 21s-7-6.2-7-11a7 7 0 1 1 14 0c0 4.8-7 11-7 11ZM12 7.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5Z',
  alert: 'M12 9v4M12 17h.01M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0Z',
  bell: 'M6 8a6 6 0 1 1 12 0c0 7 3 9 3 9H3s3-2 3-9M10.3 21a1.9 1.9 0 0 0 3.4 0',
  calendar: 'M8 2v4M16 2v4M3 10h18M5 4h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2Z',
  mail: 'M4 4h16a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2ZM22 7l-10 6L2 7',
  message: 'M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v10Z',
  nav: 'M3 11l19-9-9 19-2-8-8-2Z',
  cloud: 'M17.5 19H9a7 7 0 1 1 6.7-9h1.8a4.5 4.5 0 1 1 0 9Z',
  news: 'M4 22h16a2 2 0 0 0 2-2V4a2 2 0 0 0-2-2H8a2 2 0 0 0-2 2v16a2 2 0 0 1-2 2Zm0 0a2 2 0 0 1-2-2v-9c0-1.1.9-2 2-2h2M18 14h-8M15 18h-5M10 6h8v4h-8V6Z',
  dollar: 'M12 1v22M17 5H9.5a3.5 3.5 0 0 0 0 7h5a3.5 3.5 0 0 1 0 7H6',
  heart: 'M19 14c1.5-1.5 3-3.2 3-5.5A5.5 5.5 0 0 0 16.5 3c-1.8 0-3 .5-4.5 2-1.5-1.5-2.7-2-4.5-2A5.5 5.5 0 0 0 2 8.5c0 2.3 1.5 4 3 5.5l7 7Z',
  radio: 'M4.9 19.1a10 10 0 0 1 0-14.2M7.8 16.2a6 6 0 0 1 0-8.4M16.2 7.8a6 6 0 0 1 0 8.4M19.1 4.9a10 10 0 0 1 0 14.2M12 10a2 2 0 1 0 0 4 2 2 0 0 0 0-4Z',
  lock: 'M5 11h14a2 2 0 0 1 2 2v7a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2ZM7 11V7a5 5 0 0 1 10 0v4',
  share: 'M12 3v13M7 8l5-5 5 5M5 12v8a1 1 0 0 0 1 1h12a1 1 0 0 0 1-1v-8',
  square_plus: 'M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2ZM12 8v8M8 12h8',
  link: 'M15 3h6v6M10 14 21 3M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6',
  wifi_off: 'M2 2l20 20M8.5 16.4a5 5 0 0 1 7 0M2 8.8a15 15 0 0 1 4.2-2.7M10.7 5.1A15 15 0 0 1 22 8.8M5 12.9a10 10 0 0 1 5.2-2.8M19 12.9a10 10 0 0 0-1.8-1.4M12 20h.01',
  home: 'M3 10.5 12 3l9 7.5V20a1 1 0 0 1-1 1h-5v-6h-6v6H4a1 1 0 0 1-1-1v-9.5Z',
  target: 'M12 2v3M12 19v3M2 12h3M19 12h3M12 7a5 5 0 1 0 0 10 5 5 0 0 0 0-10ZM12 11a1 1 0 1 0 0 2 1 1 0 0 0 0-2Z',
  moon: 'M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8Z',
  snooze: 'M12 21a8 8 0 1 0 0-16 8 8 0 0 0 0 16ZM5 3 2 6M22 6l-3-3M10 10h4l-4 5h4',
  x: 'M6 6l12 12M18 6 6 18',
  note: 'M14 3H6a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V9l-6-6ZM14 3v6h6M8 13h8M8 17h5',
  week: 'M3 5h18v15H3zM3 10h18M8 3v4M16 3v4M7 14h2M11 14h2M15 14h2',
  left: 'M15 18l-6-6 6-6',
  right: 'M9 18l6-6-6-6',
  trophy: 'M8 21h8M12 17v4M7 4h10v5a5 5 0 0 1-10 0V4ZM17 5h3v2a3 3 0 0 1-3 3M7 5H4v2a3 3 0 0 0 3 3',
  activity: 'M22 12h-4l-3 9L9 3l-3 9H2',
  map: 'M9 3 3 5.5v15L9 18l6 3 6-2.5v-15L15 6 9 3ZM9 3v15M15 6v15',
  locate: 'M12 2v3M12 19v3M2 12h3M19 12h3M12 7a5 5 0 1 0 0 10 5 5 0 0 0 0-10Z',
  walk: 'M13 4a2 2 0 1 0 0 .01M9 21l2-6 3 3v3M7 12l2-4 4 1 3 3M9 8l-1 5',
  car: 'M5 17h14M6 17v2M18 17v2M4 13l2-6h12l2 6v4H4v-4ZM7.5 14h.01M16.5 14h.01',
};

function icon(name, size = 18) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(ns, 'svg');
  for (const [k, v] of Object.entries({
    viewBox: '0 0 24 24', width: size, height: size, fill: 'none', stroke: 'currentColor',
    'stroke-width': '2', 'stroke-linecap': 'round', 'stroke-linejoin': 'round', 'aria-hidden': 'true',
  })) svg.setAttribute(k, v);
  const path = document.createElementNS(ns, 'path');
  path.setAttribute('d', ICONS[name] || ICONS.sparkles);
  svg.append(path);
  return svg;
}

const KIND_ICONS = {
  briefing: 'sun', reminder: 'bell', alert: 'alert', schedule: 'calendar', travel: 'nav', weather: 'cloud',
  email: 'mail', message: 'message', news: 'news', finance: 'dollar', health: 'heart',
};
const CATEGORIES = { class: 'Class', shift: 'Shift', gig: 'Gig' };
const catOf = (item) => (item.category && CATEGORIES[item.category] ? item.category : 'other');

// ---- time

const fmtTime = (d) => d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
const startOfDay = (d) => new Date(d.getFullYear(), d.getMonth(), d.getDate());
const addDays = (d, n) => new Date(d.getFullYear(), d.getMonth(), d.getDate() + n, d.getHours(), d.getMinutes());
const atHour = (d, hour, min = 0) => new Date(d.getFullYear(), d.getMonth(), d.getDate(), hour, min);
const sameDay = (a, b) => startOfDay(a).getTime() === startOfDay(b).getTime();
const localDate = (d = new Date()) =>
  `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
const parseLocalDate = (s) => {
  const [y, m, d] = s.split('-').map(Number);
  return new Date(y, m - 1, d);
};
const startOfWeek = (d) => addDays(startOfDay(d), -((d.getDay() + 6) % 7)); // Monday
const rtf = new Intl.RelativeTimeFormat(undefined, { numeric: 'auto', style: 'short' });

function ago(date) {
  const s = Math.round((date - Date.now()) / 1000);
  if (Math.abs(s) < 45) return 'just now';
  const m = Math.round(s / 60);
  if (Math.abs(m) < 60) return rtf.format(m, 'minute');
  const hr = Math.round(m / 60);
  if (Math.abs(hr) < 24) return rtf.format(hr, 'hour');
  return rtf.format(Math.round(hr / 24), 'day');
}

/** "2d 4h", "5h 20m", "12m". */
function span(ms) {
  const m = Math.max(1, Math.round(Math.abs(ms) / 60000));
  const d = Math.floor(m / 1440), hr = Math.floor((m % 1440) / 60), mm = m % 60;
  return d ? `${d}d${hr ? ` ${hr}h` : ''}` : hr ? `${hr}h${mm ? ` ${mm}m` : ''}` : `${mm}m`;
}

/** Countdown text: "due in 2d 4h" / "3h 10m overdue", or "starts in …" for events. */
function countdown(target, now = new Date(), verb = 'due') {
  const ms = target - now;
  if (verb === 'starts') return ms > 0 ? `starts in ${span(ms)}` : 'started';
  if (verb === 'leave') return ms > 0 ? `in ${span(ms)}` : `${span(ms)} ago`;
  return ms >= 0 ? `due in ${span(ms)}` : `${span(ms)} overdue`;
}

function dueText(due, now = new Date()) {
  if (sameDay(due, now)) return `Today ${fmtTime(due)}`;
  if (sameDay(due, addDays(now, 1))) return `Tomorrow ${fmtTime(due)}`;
  const days = Math.round((startOfDay(due) - startOfDay(now)) / 86400000);
  if (days > 0 && days < 7) return `${due.toLocaleDateString([], { weekday: 'short' })} ${fmtTime(due)}`;
  return due.toLocaleString([], { month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
}

const isSnoozed = (t, now = new Date()) => Boolean(t.snoozed_until) && new Date(t.snoozed_until) > now;

// ---------------------------------------------------------------- API

class AuthError extends Error {}

async function api(method, path, body) {
  let res;
  try {
    res = await fetch(path, {
      method,
      credentials: 'same-origin',
      cache: 'no-store',
      headers: {
        accept: 'application/json',
        'x-instinct-client': 'web', // required for cookie-authenticated writes (CSRF guard)
        ...(body !== undefined ? { 'content-type': 'application/json' } : {}),
      },
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
  } catch {
    throw new Error("Can't reach the bridge. Check your connection.");
  }
  const data = await res.json().catch(() => ({}));
  if (res.status === 401 && path !== '/v1/pair') throw new AuthError(data.error || 'Unauthorized');
  if (!res.ok) throw new Error(data.error || `Something went wrong (${res.status})`);
  return data;
}

// ---------------------------------------------------------------- state

const store = {
  get(k, fallback) {
    try {
      const v = localStorage.getItem(k);
      return v === null ? fallback : JSON.parse(v);
    } catch {
      return fallback;
    }
  },
  set(k, v) {
    try {
      localStorage.setItem(k, JSON.stringify(v));
    } catch {}
  },
};

const state = {
  phase: 'loading', // loading | install | pair | app
  tab: new URLSearchParams(location.search).get('tab') || 'today',
  device: null,
  today: null,
  todos: [],
  actions: [],
  notes: [],
  week: null,
  weekStart: null,
  settings: null,
  activity: null,
  statusOpen: false,
  lastSynced: 0,
  error: null,
  showDone: false,
  focus: store.get('focus', false),
  quickTitle: '',
  capture: { text: '', kind: 'todo', due: '', showDue: false, busy: false },
  sendingHome: false,
  expanded: new Set(),
  interacting: false,
  push: { supported: 'PushManager' in window && 'serviceWorker' in navigator, permission: typeof Notification !== 'undefined' ? Notification.permission : 'unsupported', subscribed: false, message: null, busy: false },
};

const isIOS = /iPhone|iPad|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1);
const isStandalone = window.matchMedia('(display-mode: standalone)').matches || navigator.standalone === true;

let lastDataKey = '';

async function refresh({ force = false } = {}) {
  if (state.phase !== 'app') return;
  try {
    const [today, todos, actions, notes, week] = await Promise.all([
      api('GET', `/v1/today?date=${localDate()}`),
      api('GET', '/v1/todos'),
      api('GET', '/v1/actions'),
      api('GET', '/v1/notes'),
      state.tab === 'week' ? api('GET', `/v1/week?start=${state.weekStart || localDate()}`) : Promise.resolve(state.week),
    ]);
    state.lastSynced = Date.now();
    store.set('paired', true);
    // Last good data, so opening the app with no signal still shows your day (this phone only).
    store.set('snapshot', { at: state.lastSynced, today, todos: todos.todos, actions: actions.actions, notes: notes.notes });
    const key = JSON.stringify([today, todos.todos, actions.actions, notes.notes, week]);
    const hadError = state.error;
    state.error = null;
    if (key !== lastDataKey || force || hadError) {
      lastDataKey = key;
      Object.assign(state, { today, todos: todos.todos, actions: actions.actions, notes: notes.notes, week });
      softRender();
      updateBadge();
    } else {
      updateLive();
    }
  } catch (e) {
    if (e instanceof AuthError) return signedOut('This phone was unpaired. Pair it again to keep getting updates.');
    state.error = e.message;
    softRender(); // never yank the keyboard away just because the network blinked
  }
}

function signedOut(message) {
  store.set('paired', false);
  store.set('snapshot', null);
  // Saved places (with their coordinates) are this phone's data too.
  store.set('placeCache3', {});
  placeCache.clear();
  state.phase = 'pair';
  state.error = message || null;
  state.today = null;
  state.todos = [];
  lastDataKey = '';
  render();
}

function updateBadge() {
  if (!('setAppBadge' in navigator)) return;
  const now = new Date();
  const n = state.todos.filter((t) => !t.done && !isSnoozed(t, now) && t.due_at && (new Date(t.due_at) < now || sameDay(new Date(t.due_at), now))).length;
  (n ? navigator.setAppBadge(n) : navigator.clearAppBadge()).catch(() => {});
}

// ---------------------------------------------------------------- toast (with undo)

const toastEl = h('div', { class: 'toast', role: 'status', hidden: true });
document.body.append(toastEl);
let toastTimer = null;

/** iOS can drop "click" on fixed-position overlays; act on pointerup too (once). */
function toastButton(undo) {
  let fired = false;
  const run = (e) => {
    e.preventDefault();
    e.stopPropagation();
    if (fired) return;
    fired = true;
    clearTimeout(toastTimer);
    toastEl.hidden = true;
    undo();
  };
  return h('button', { type: 'button', onclick: run }, 'Undo');
}

function toast(message, undo) {
  clearTimeout(toastTimer);
  toastEl.replaceChildren(
    ...[h('span', null, message), undo ? toastButton(undo) : null].filter(Boolean),
  );
  toastEl.hidden = false;
  toastTimer = setTimeout(() => (toastEl.hidden = true), undo ? 10000 : 3000);
}

// ---------------------------------------------------------------- rendering

const root = document.getElementById('app');

/** True while you're typing in a text field: background refreshes wait so the keyboard isn't dismissed. */
function isTyping() {
  const a = document.activeElement;
  return Boolean(a && root.contains(a) && (a.tagName === 'TEXTAREA' || a.tagName === 'SELECT' || (a.tagName === 'INPUT' && !['checkbox', 'radio', 'button', 'submit'].includes(a.type))));
}

let renderPending = false;
/** For background updates (polling, timers): defers while typing. */
function softRender() {
  if (isTyping() || state.interacting || editor.open) renderPending = true;
  else render();
}

function render() {
  renderPending = false;
  state.interacting = false; // a swipe in progress is on an element that's about to be replaced
  // Keep focus/caret in text fields across re-renders.
  const active = document.activeElement;
  const focusId = active && active.id && root.contains(active) ? active.id : null;
  const caret = focusId && 'selectionStart' in active ? active.selectionStart : null;
  const scroll = window.scrollY;

  let view;
  if (state.phase === 'loading') view = h('div', { class: 'center muted' }, 'Loading…');
  else if (state.phase === 'install') view = installView();
  else if (state.phase === 'pair') view = pairView();
  else {
    const screen = { todos: todosView, week: weekView, map: mapView, settings: settingsView }[state.tab] || todayView;
    try {
      view = h('div', null, screen(), tabBar());
    } catch (e) {
      // Never leave the user stuck on a stale screen: show what went wrong, keep the tabs usable.
      console.error(e);
      view = h('div', null, h('div', { class: 'screen' },
        h('div', { class: 'error', role: 'alert' }, icon('alert', 18), h('span', null, "This screen couldn't be shown. Pull to refresh or try another tab."))), tabBar());
    }
  }
  root.replaceChildren(view);

  window.scrollTo(0, scroll);
  if (state.phase === 'app' && state.tab === 'map') setTimeout(afterMapRender, 0);
  if (state.phase === 'app' && (state.tab === 'today' || state.tab === 'map')) resolveSchedulePlaces();
  if (focusId) {
    const el = document.getElementById(focusId);
    if (el) {
      el.focus({ preventScroll: true });
      if (caret != null && el.setSelectionRange) {
        try {
          el.setSelectionRange(caret, caret);
        } catch {}
      }
    }
  }
}

function liveIndicator() {
  const on = Date.now() - state.lastSynced < 60000;
  return h('span', { class: `live${on ? ' on' : ''}`, id: 'live' }, h('span', { class: 'dot' }), on ? 'Live' : 'Offline');
}

function updateLive() {
  const el = document.getElementById('live');
  if (el) el.replaceWith(liveIndicator());
}

// One persistent live region: VoiceOver hears each new message once, not on every redraw.
const announcer = h('div', { class: 'sr-only', 'aria-live': 'polite', role: 'status' });
document.body.append(announcer);
let lastAnnounced = '';
function announce(text) {
  if (text && text !== lastAnnounced) announcer.textContent = text;
  lastAnnounced = text || '';
}

function errorBanner() {
  announce(state.error);
  return state.error ? h('div', { class: 'error' }, icon('wifi_off', 18), h('span', null, state.error)) : null;
}

function tabBar() {
  const now = new Date();
  const overdue = state.todos.filter((t) => !t.done && !isSnoozed(t, now) && t.due_at && new Date(t.due_at) < now).length;
  const tab = (id, label, ic, count) =>
    h('button', { 'aria-current': state.tab === id ? 'page' : null, onclick: () => go(id) },
      icon(ic, 22), label, count ? h('span', { class: 'count', 'aria-label': `${count} overdue` }, count) : null);
  return h('nav', { class: 'tabbar', 'aria-label': 'Sections' },
    tab('today', 'Today', 'sun'), tab('todos', 'Deadlines', 'list', overdue), tab('week', 'Week', 'week'), tab('map', 'Map', 'map'), tab('settings', 'Settings', 'sliders'));
}

function go(tab) {
  state.tab = tab;
  history.replaceState(null, '', tab === 'today' ? '/' : `/?tab=${tab}`);
  render();
  window.scrollTo(0, 0);
  if (tab === 'settings') loadSettings();
  if (tab === 'week') loadWeek(state.weekStart || localDate());
  if (tab === 'map') {
    if (!state.settings) loadSettings();
    locateIfAllowed().then((p) => {
      if (p) {
        mapState.fitted = false;
        if (!mapState.places.length) loadNearby();
        else softRender();
      }
    });
  }
}

// ---- Agent status strip

function statusStrip() {
  const st = state.today && state.today.agent_status;
  if (!st) return null;
  const stale = Date.now() - Date.parse(st.updated_at) > 10 * 60000;
  const busy = !stale && (st.state === 'working' || st.state === 'waiting');
  const recent = state.statusOpen && state.activity ? state.activity.recent : null;
  return h('div', { class: `status-strip ${st.state}${stale ? ' stale' : ''}` },
    h('button', {
      class: 'status-main',
      'aria-expanded': String(state.statusOpen),
      onclick: async () => {
        state.statusOpen = !state.statusOpen;
        render();
        if (state.statusOpen) {
          try {
            state.activity = await api('GET', '/v1/status');
            render();
          } catch {}
        }
      },
    },
      h('span', { class: `status-dot${busy ? ' pulse' : ''}` }),
      h('span', { class: 'status-label' }, st.label),
      h('span', { class: 'status-time' }, stale ? `last update ${ago(new Date(st.updated_at))}` : ago(new Date(st.updated_at)))),
    st.detail && !stale ? h('div', { class: 'status-detail' }, st.detail) : null,
    recent ? h('ol', { class: 'status-recent', 'aria-label': 'Recent activity' },
      recent.map((r) => h('li', null, h('span', null, r.label), h('time', null, fmtTime(new Date(r.updated_at)))))) : null);
}

// ---- Today

function greeting(now) {
  const hr = now.getHours();
  return hr >= 5 && hr < 12 ? 'Good morning' : hr >= 12 && hr < 17 ? 'Good afternoon' : hr >= 17 && hr < 23 ? 'Good evening' : 'Up late';
}

function focusToggle() {
  return h('button', {
    class: `chip-toggle${state.focus ? ' on' : ''}`,
    'aria-pressed': String(state.focus),
    onclick: () => {
      state.focus = !state.focus;
      store.set('focus', state.focus);
      render();
    },
  }, icon('target', 15), 'Focus');
}

function remainingSchedule(now) {
  return (state.today ? state.today.schedule : []).filter((s) => {
    if (s.all_day) return true;
    const end = s.end ? new Date(s.end) : s.start ? new Date(new Date(s.start).getTime() + 3600000) : null;
    return !end || end > now;
  });
}

function nextDue(now) {
  return state.todos
    .filter((t) => !t.done && t.due_at && !isSnoozed(t, now))
    .sort((a, b) => a.due_at.localeCompare(b.due_at))[0];
}

function todayView() {
  const now = new Date();
  const t = state.today;
  if (state.focus) return focusView(now);
  const endOfToday = addDays(startOfDay(now), 1);
  const due = state.todos.filter((x) => !x.done && x.due_at && new Date(x.due_at) < endOfToday && !isSnoozed(x, now));

  return h('div', { class: 'screen' },
    statusStrip(),
    h('div', { class: 'topbar' }, h('p', { class: 'eyebrow' }, greeting(now)), h('div', { class: 'topbar-right' }, focusToggle(), liveIndicator())),
    h('h1', null, now.toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric' })),
    errorBanner(),
    leaveBanner(now),
    homeCard(now),
    h('section', { class: 'hero', 'aria-label': 'Briefing' },
      h('div', { class: 'label' }, icon('sparkles', 14), 'Briefing'),
      h('p', { class: 'headline' }, t ? t.headline || "Instinct hasn't sent today's briefing yet." : 'Syncing…'),
      t && t.summary ? h('p', { class: 'summary' }, t.summary) : null,
      t && t.updated_at ? h('div', { class: 'stamp' }, `Updated ${ago(new Date(t.updated_at))}`) : null),
    quickCapture(),

    t && t.schedule.length
      ? [h('h2', null, icon('calendar', 20), 'Schedule'), h('div', { class: 'card' }, t.schedule.map((s) => scheduleRow(s, now)))]
      : null,

    due.length
      ? [h('h2', null, icon('list', 20), 'Due today'),
        h('div', { class: 'card' }, due.slice(0, 6).map((x) => todoRow(x, now))),
        due.length > 6 ? h('button', { class: 'link-btn', onclick: () => go('todos') }, `See all ${due.length}`) : null]
      : null,

    winsCard(now),
    updatesSection(now));
}

function focusView(now) {
  const next = nextDue(now);
  const rest = remainingSchedule(now);
  return h('div', { class: 'screen focus' },
    statusStrip(),
    h('div', { class: 'topbar' }, h('p', { class: 'eyebrow' }, 'Focus mode'), h('div', { class: 'topbar-right' }, focusToggle(), liveIndicator())),
    h('h1', null, 'Next up'),
    errorBanner(),
    next
      ? h('section', { class: `next-card${new Date(next.due_at) < now ? ' overdue' : ''}` },
        h('div', { class: 'next-countdown' }, countdown(new Date(next.due_at), now)),
        h('p', { class: 'next-title' }, next.title),
        h('div', { class: 'meta' }, h('span', null, icon('clock', 12), dueText(new Date(next.due_at), now)), next.notes ? h('span', null, next.notes) : null),
        h('button', { class: 'btn', onclick: () => toggle(next) }, icon('check', 18), ' Done'))
      : h('div', { class: 'empty' }, icon('check', 40), h('b', null, 'Nothing due'), 'Enjoy the breathing room.'),
    h('h2', null, icon('calendar', 20), 'Rest of today'),
    rest.length ? h('div', { class: 'card' }, rest.map((s) => scheduleRow(s, now))) : h('p', { class: 'muted' }, 'Nothing else on the schedule today.'));
}

/** Most urgent upcoming "leave by" in the next 90 minutes. */
function leaveBanner(now) {
  const items = (state.today ? state.today.schedule : [])
    .filter((s) => s.leave_by && (!s.start || new Date(s.start) > now))
    .map((s) => ({ s, at: new Date(s.leave_by) }))
    .filter(({ at }) => at - now < 90 * 60000 && now - at < 15 * 60000)
    .sort((a, b) => a.at - b.at);
  if (!items.length) return null;
  const { s, at } = items[0];
  const late = at < now;
  const dest = placeFor(s) || (s.location ? { address: s.location, name: s.title } : null);
  return h('div', { class: `leave-banner${late ? ' late' : at - now < 15 * 60000 ? ' soon' : ''}` },
    icon('nav', 18),
    h('div', { class: 'leave-text' },
      h('b', null, late ? `Leave now for ${s.title}` : `Leave by ${fmtTime(at)} for ${s.title}`),
      h('span', null, late ? `You were due to leave ${countdown(at, now, 'leave')}` : countdown(at, now, 'leave'))),
    dest ? directionsLink(dest, 'Go') : null);
}

// ---- Get me home

const ACTION_LABELS = {
  pending: 'Request sent', acknowledged: 'Instinct got your request', in_progress: 'On it',
  done: 'Done', cancelled: 'Cancelled', failed: "Couldn't complete",
};

function homeCard(now) {
  const act = state.actions.find((a) => a.type === 'ride_home' && (a.open || now - new Date(a.updated_at) < 30 * 60000));
  if (act && act.status !== 'cancelled') {
    return h('section', { class: `home-card ${act.status}` },
      h('div', { class: 'home-icon' }, icon('home', 20)),
      h('div', { class: 'home-text' },
        h('b', null, ACTION_LABELS[act.status] || act.status, act.status === 'pending' ? ` · ${fmtTime(new Date(act.created_at))}` : ''),
        h('span', null, act.note || (act.open ? 'Instinct will update you here.' : `Updated ${ago(new Date(act.updated_at))}`)),
        act.open && act.pickup ? h('span', { class: 'shared' }, icon('locate', 12), ' Your location was shared') : null,
        state.settings && state.settings.home ? directionsLink({ ...state.settings.home, name: 'Home' }, 'Transit home instead', 'transit') : null),
      act.open
        ? h('button', {
          class: 'link-btn',
          onclick: async () => {
            try {
              const { action } = await api('POST', `/v1/actions/${encodeURIComponent(act.id)}/cancel`);
              state.actions = state.actions.map((a) => (a.id === action.id ? action : a));
              toast('Request cancelled');
              render();
            } catch (e) {
              handleError(e);
            }
          },
        }, 'Cancel')
        : h('button', { class: 'link-btn', onclick: getMeHome }, 'Again'));
  }
  return h('button', { class: 'home-btn', onclick: getMeHome, disabled: state.sendingHome },
    icon('home', 20), state.sendingHome ? 'Sending…' : 'Get me home');
}

async function getMeHome() {
  state.sendingHome = true;
  render();
  try {
    // Share where you are so Instinct knows where to pick you up (you can turn this off in Settings).
    let pickup;
    if (store.get('shareRideLocation', true)) {
      const p = await locate({ quiet: true, timeout: 8000 });
      if (p) pickup = { lat: p.lat, lon: p.lon, accuracy_m: Math.round(p.accuracy || 0) };
    }
    const { action, created } = await api('POST', '/v1/actions', { type: 'ride_home', ...(pickup ? { pickup } : {}) });
    state.actions = [action, ...state.actions.filter((a) => a.id !== action.id)];
    toast(created ? 'Request sent to Instinct' : 'Already sent — Instinct is on it');
    if (navigator.vibrate) navigator.vibrate(15);
  } catch (e) {
    handleError(e);
  }
  state.sendingHome = false;
  render();
}

// ---- Quick capture

function quickCapture() {
  const c = state.capture;
  const tooLong = false; // shown by the live hint instead
  const kindBtn = (kind, label) => h('button', {
    type: 'button', 'aria-pressed': String(c.kind === kind),
    onclick: () => { c.kind = kind; render(); },
  }, label);
  const recent = state.notes.slice(0, 3);
  return h('section', { class: 'capture', 'aria-label': 'Quick capture' },
    h('form', {
      onsubmit: async (e) => {
        e.preventDefault();
        let text = c.text.trim();
        if (!text || c.busy) return;
        c.busy = true;
        let due = c.showDue && c.due ? new Date(c.due).toISOString() : undefined;
        const parsed = !c.showDue && !c.ignoreParse ? parseWhen(text) : null;
        if (parsed) {
          text = parsed.title;
          due = parsed.due.toISOString();
        }
        try {
          if (c.kind === 'todo') {
            state.todos.push((await api('POST', '/v1/todos', { title: text, ...(due ? { due_at: due } : {}) })).todo);
            toast('Added to Deadlines');
          } else {
            state.notes.unshift((await api('POST', '/v1/notes', { text, ...(due ? { due_at: due } : {}) })).note);
            toast('Note sent to Instinct');
          }
          Object.assign(c, { text: '', due: '', showDue: false, ignoreParse: false });
        } catch (err) {
          handleError(err);
        }
        c.busy = false;
        render();
      },
    },
      h('div', { class: 'capture-row' },
        h('input', {
          id: 'capture-text', type: 'text', value: c.text, autocomplete: 'off', enterkeyhint: 'send',
          maxlength: c.kind === 'todo' ? '300' : '2000',
          placeholder: c.kind === 'todo' ? 'Capture a to-do…' : 'Jot a note for Instinct…',
          'aria-label': c.kind === 'todo' ? 'New to-do' : 'New note',
          oninput: (e) => {
            c.text = e.target.value;
            c.ignoreParse = false;
            updateCaptureHint();
          },
        }),
        h('button', { type: 'submit', class: 'capture-send', 'aria-label': 'Add', disabled: c.busy }, icon('plus', 20))),
      h('div', { class: 'capture-opts' },
        h('div', { class: 'segmented small', role: 'group', 'aria-label': 'Capture as' }, kindBtn('todo', 'To-do'), kindBtn('note', 'Note')),
        c.showDue
          ? h('input', {
            type: 'datetime-local', class: 'capture-due', value: c.due || toLocalInput(defaultDeadline()), 'aria-label': 'Due',
            oninput: (e) => (c.due = e.target.value),
          })
          : h('button', { type: 'button', class: 'link-btn small', onclick: () => { c.showDue = true; c.due = toLocalInput(defaultDeadline()); render(); } }, icon('clock', 14), ' Add due date'),
        c.showDue ? h('button', { type: 'button', class: 'icon-x', 'aria-label': 'Remove due date', onclick: () => { c.showDue = false; c.due = ''; render(); } }, icon('x', 14)) : null),
      captureHintEl(tooLong)),
    recent.length ? h('ul', { class: 'notes-list', 'aria-label': 'Recent notes' },
      recent.map((n) => h('li', null,
        icon('note', 14),
        h('span', { class: 'note-text' }, n.text),
        h('span', { class: `note-state${n.handled ? ' ok' : ''}` }, n.handled ? 'Handled' : ago(new Date(n.created_at))),
        h('button', {
          class: 'icon-x', 'aria-label': 'Delete note',
          onclick: async () => {
            state.notes = state.notes.filter((x) => x.id !== n.id);
            render();
            try {
              await api('DELETE', `/v1/notes/${encodeURIComponent(n.id)}`);
            } catch (e) {
              handleError(e);
            }
          },
        }, icon('x', 13))))) : null);
}

// The hint under quick capture updates in place, so typing never re-renders the input.
let captureHint = null;
function captureHintEl() {
  captureHint = h('div', { class: 'capture-hint', 'aria-live': 'polite' });
  fillCaptureHint();
  return captureHint;
}

function updateCaptureHint() {
  if (captureHint && captureHint.isConnected !== false) fillCaptureHint();
}

function fillCaptureHint() {
  const c = state.capture;
  const parsed = !c.showDue && !c.ignoreParse ? parseWhen(c.text) : null;
  const title = parsed ? parsed.title : c.text.trim();
  captureHint.replaceChildren(...[
    parsed ? h('span', { class: `parsed-chip${parsed.past ? ' past' : ''}` }, icon('clock', 13), ` ${dueText(parsed.due)}${parsed.past ? ' (already passed)' : ''}`,
      h('button', { type: 'button', class: 'icon-x', 'aria-label': 'Keep the date words in the title', onclick: () => { c.ignoreParse = true; fillCaptureHint(); } }, icon('x', 12))) : null,
    c.kind === 'todo' && title.length > 60 ? h('p', { class: 'hint' }, `${title.length}/60 — shorter titles read better on the lock screen.`) : null,
  ].filter(Boolean));
}

// ---- Schedule rows

function scheduleRow(s, now) {
  const start = s.start && new Date(s.start);
  const end = s.end ? new Date(s.end) : start ? new Date(start.getTime() + 3600000) : null;
  const happening = !s.all_day && start && start <= now && now < end;
  const past = !s.all_day && end && end < now;
  const cat = catOf(s);
  const leave = s.leave_by && !past && !happening ? new Date(s.leave_by) : null;
  return h('div', { class: `row sched cat-${cat}${happening ? ' now' : ''}${past ? ' past' : ''}` },
    h('div', { class: 'times' },
      s.all_day ? h('b', null, 'All day') : start ? [h('b', null, fmtTime(start)), s.end ? h('span', null, fmtTime(new Date(s.end))) : null] : null),
    h('div', { class: 'bar' }),
    h('div', { class: 'what' },
      h('b', null, s.title), happening ? h('span', { class: 'badge-now' }, 'NOW') : null,
      s.category ? h('span', { class: `cat-tag cat-${cat}` }, CATEGORIES[cat] || s.category) : null,
      s.location ? h('div', { class: 'sub' }, icon('pin', 13), s.location, (() => { const d = fromYou(placeFor(s)); return d ? h('span', { class: 'dist' }, ` · ${d}`) : null; })()) : null,
      s.location && !past ? h('div', { class: 'sub' }, directionsLink(placeFor(s) || { address: s.location, name: s.title })) : null,
      leave ? h('div', { class: `sub leave${leave < now ? ' late' : leave - now < 30 * 60000 ? ' soon' : ''}` },
        icon('nav', 13), `Leave by ${fmtTime(leave)} · ${countdown(leave, now, 'leave')}`) : null,
      cat === 'gig' && start && start > now ? h('div', { class: 'sub countdown-text' }, icon('clock', 13), countdown(start, now, 'starts')) : null,
      s.notes ? h('div', { class: 'sub' }, s.notes) : null));
}

// ---- Wins

function winsCard(now) {
  const monday = startOfWeek(now);
  const doneThisWeek = state.todos.filter((t) => t.done && t.due_at && t.completed_at && new Date(t.completed_at) >= monday);
  const hit = doneThisWeek.filter((t) => new Date(t.completed_at) <= new Date(t.due_at));
  if (!hit.length) return null;
  return h('section', { class: 'wins', 'aria-label': 'Wins this week' },
    h('div', { class: 'wins-icon' }, icon('trophy', 18)),
    h('div', null,
      h('b', null, `${hit.length} deadline${hit.length === 1 ? '' : 's'} hit this week`),
      h('span', null, hit.slice(0, 3).map((t) => t.title).join(' · ') + (hit.length > 3 ? ` +${hit.length - 3} more` : ''))));
}

// ---- Updates feed

function visibleUpdates(now) {
  return (state.today ? state.today.updates : []).filter((u) => !u.dismissed && !(u.expires_at && new Date(u.expires_at) <= now));
}

function updatesSection(now) {
  const updates = visibleUpdates(now);
  const unread = updates.filter((u) => !u.read).length;
  return [
    h('div', { class: 'section-head' },
      h('h2', null, icon('radio', 20), 'Live updates'),
      unread > 1 ? h('button', {
        class: 'link-btn small',
        onclick: async () => {
          updates.forEach((u) => (u.read = true));
          render();
          try {
            await api('POST', '/v1/updates/read-all');
          } catch (e) {
            handleError(e);
          }
        },
      }, 'Mark all read') : null),
    updates.length
      ? [updates.map(updateCard), h('p', { class: 'footnote center-text' }, 'Swipe left to dismiss.')]
      : h('p', { class: 'muted' }, "Nothing new. Instinct will post here when there's something you need to know."),
  ];
}

async function updateAction(u, action, apply) {
  apply(u);
  render();
  try {
    await api('POST', `/v1/updates/${encodeURIComponent(u.id)}/${action}`);
  } catch (e) {
    handleError(e);
  }
}

function dismissUpdate(u) {
  updateAction(u, 'dismiss', (x) => { x.dismissed = true; x.read = true; });
  toast('Update dismissed', () => updateAction(u, 'restore', (x) => (x.dismissed = false)));
}

function updateCard(u) {
  const open = state.expanded.has(u.id);
  const card = h('div', {
    class: `update ${u.priority}${u.read ? ' read' : ' unread'}${open ? ' open' : ''}`,
    role: 'button', tabindex: '0', 'aria-expanded': String(open),
    onclick: () => {
      if (card.dataset.swiped) return;
      if (open) state.expanded.delete(u.id);
      else state.expanded.add(u.id);
      if (!u.read) updateAction(u, 'read', (x) => (x.read = true));
      else render();
    },
    onkeydown: (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault();
        card.click();
      }
    },
  },
    h('span', { class: 'ico' }, icon(KIND_ICONS[u.kind] || 'sparkles', 17)),
    h('span', { class: 'body' },
      h('span', { class: 'head' }, h('span', { class: 'title' }, u.title), h('span', { class: 'when' }, ago(new Date(u.created_at)))),
      u.priority === 'urgent' || u.priority === 'high' ? h('div', { class: 'prio' }, u.priority.toUpperCase()) : null,
      u.body ? h('span', { class: 'text' }, u.body) : null,
      u.expires_at && open ? h('span', { class: 'expires' }, `Disappears ${ago(new Date(u.expires_at))}`) : null,
      open ? h('span', { class: 'update-actions' },
        u.url ? h('a', { href: u.url, target: '_blank', rel: 'noopener noreferrer', onclick: (e) => e.stopPropagation() }, icon('link', 15), 'Open link') : null,
        h('button', {
          class: 'link-btn small',
          onclick: (e) => {
            e.stopPropagation();
            updateAction(u, u.read ? 'unread' : 'read', (x) => (x.read = !x.read));
          },
        }, u.read ? 'Mark unread' : 'Mark read'),
        h('button', { class: 'link-btn small danger-text', onclick: (e) => { e.stopPropagation(); dismissUpdate(u); } }, 'Dismiss')) : null),
    u.read ? null : h('span', { class: 'unread-dot', 'aria-label': 'Unread' }));
  swipeToDismiss(card, () => dismissUpdate(u));
  return card;
}

/** Horizontal swipe left past a threshold dismisses; vertical scrolling is untouched. */
function swipeToDismiss(el, onDismiss) {
  let x0 = null, y0 = 0, dx = 0, dragging = false;
  el.addEventListener('pointerdown', (e) => {
    x0 = e.clientX;
    y0 = e.clientY;
    dx = 0;
    dragging = false;
  });
  el.addEventListener('pointermove', (e) => {
    if (x0 === null) return;
    const ddx = e.clientX - x0, ddy = e.clientY - y0;
    if (!dragging && Math.abs(ddx) > 12 && Math.abs(ddx) > Math.abs(ddy) * 1.5) {
      dragging = true;
      state.interacting = true;
      el.setPointerCapture(e.pointerId);
      el.classList.add('dragging');
    }
    if (dragging) {
      dx = Math.min(0, ddx);
      css(el, { transform: `translateX(${dx}px)`, opacity: String(Math.max(0.3, 1 + dx / 320)) });
    }
  });
  const end = () => {
    if (dragging) {
      el.dataset.swiped = '1';
      setTimeout(() => delete el.dataset.swiped, 60);
      el.classList.remove('dragging');
      if (dx < -100) {
        css(el, { transform: 'translateX(-110%)', opacity: '0' });
        setTimeout(() => {
          state.interacting = false;
          onDismiss();
        }, 160);
        x0 = null;
        return;
      }
      css(el, { transform: '', opacity: '' });
    }
    state.interacting = false;
    x0 = null;
    dragging = false;
  };
  el.addEventListener('pointerup', end);
  el.addEventListener('pointercancel', end);
}

// ---- Deadlines (to-do) view

function todoRow(t, now = new Date()) {
  const due = t.due_at ? new Date(t.due_at) : null;
  const overdue = due && !t.done && due < now;
  const snoozed = isSnoozed(t, now);
  return h('div', {
    class: `row todo${t.done ? ' done' : ''}${overdue ? ' overdue' : ''}`, role: 'button', tabindex: '0',
    'aria-label': `${t.title}${due ? `, ${countdown(due, now)}` : ''}. Opens details.`,
    onclick: () => openEditor(t), onkeydown: (e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); openEditor(t); } },
  },
    h('button', {
      class: `check${t.done ? ' done' : ''}${t.priority === 'urgent' && !t.done ? ' urgent' : ''}`,
      'aria-label': t.done ? `Mark "${t.title}" not done` : `Mark "${t.title}" done`,
      onclick: (e) => {
        e.stopPropagation();
        toggle(t);
      },
    }, t.done ? icon('check', 16) : null),
    h('div', { class: 'main' },
      h('div', { class: 'title' }, t.title),
      h('div', { class: 'meta' },
        due && !t.done ? h('span', { class: `countdown-pill${overdue ? ' overdue' : sameDay(due, now) ? ' today' : ''}` }, countdown(due, now)) : null,
        due ? h('span', null, icon('clock', 12), dueText(due, now)) : null,
        snoozed ? h('span', { class: 'snoozed' }, icon('snooze', 12), `Snoozed till ${dueText(new Date(t.snoozed_until), now)}`) : null,
        t.priority === 'high' || t.priority === 'urgent' ? h('span', { class: `flag-${t.priority}` }, icon('flag', 12), t.priority[0].toUpperCase() + t.priority.slice(1)) : null,
        t.source === 'agent' ? h('span', { class: 'agent' }, icon('sparkles', 12), 'Instinct') : null),
      t.notes && !t.done ? h('div', { class: 'notes' }, t.notes) : null));
}

function todoGroups(now) {
  if (state.showDone) {
    const done = state.todos.filter((t) => t.done).sort((a, b) => (b.completed_at || '').localeCompare(a.completed_at || ''));
    return done.length ? [['Completed', done]] : [];
  }
  const open = state.todos.filter((t) => !t.done);
  const active = open.filter((t) => !isSnoozed(t, now));
  const d1 = addDays(startOfDay(now), 1), d7 = addDays(startOfDay(now), 7);
  const by = (fn) => active.filter((t) => t.due_at && fn(new Date(t.due_at))).sort((a, b) => a.due_at.localeCompare(b.due_at));
  return [
    ['Overdue', by((d) => d < now)],
    ['Today', by((d) => d >= now && d < d1)],
    ['This week', by((d) => d >= d1 && d < d7)],
    ['Later', by((d) => d >= d7)],
    ['No deadline', active.filter((t) => !t.due_at)],
    ['Snoozed', open.filter((t) => isSnoozed(t, now)).sort((a, b) => a.snoozed_until.localeCompare(b.snoozed_until))],
  ].filter(([, items]) => items.length);
}

function todosView() {
  const now = new Date();
  const groups = todoGroups(now);
  return h('div', { class: 'screen' },
    h('div', { class: 'topbar' },
      h('div', { class: 'segmented', role: 'group', 'aria-label': 'Show' },
        h('button', { 'aria-pressed': String(!state.showDone), onclick: () => { state.showDone = false; render(); } }, 'Open'),
        h('button', { 'aria-pressed': String(state.showDone), onclick: () => { state.showDone = true; render(); } }, 'Done')),
      h('button', { class: 'icon-btn', 'aria-label': 'New to-do with deadline', onclick: () => openEditor(null) }, icon('plus', 22))),
    h('h1', null, 'Deadlines'),
    errorBanner(),
    state.showDone ? null : h('form', {
      class: 'quick',
      onsubmit: (e) => {
        e.preventDefault();
        const title = state.quickTitle.trim();
        if (!title) return;
        state.quickTitle = '';
        createTodo({ title }).catch(() => {});
        render();
      },
    }, icon('plus', 22), h('input', {
      id: 'quick-add', type: 'text', placeholder: 'Add a to-do', enterkeyhint: 'done', autocomplete: 'off', maxlength: '300',
      value: state.quickTitle, oninput: (e) => (state.quickTitle = e.target.value), 'aria-label': 'Add a to-do',
    })),
    groups.length
      ? groups.map(([title, items]) => [
        h('div', { class: `section-label${title === 'Overdue' ? ' overdue-label' : ''}` }, title, h('span', { class: 'group-count' }, items.length)),
        h('div', { class: `card${title === 'Overdue' ? ' overdue-card' : ''}` }, items.map((t) => todoRow(t, now))),
      ])
      : h('div', { class: 'empty' }, icon(state.showDone ? 'check' : 'sparkles', 40),
        h('b', null, state.showDone ? 'Nothing completed yet' : 'All clear'),
        state.showDone ? 'Finished to-dos from the last week show up here.' : 'Add a to-do above, or Instinct will add them for you.'));
}

async function toggle(t) {
  const done = !t.done;
  const before = { done: t.done, completed_at: t.completed_at };
  t.done = done; // optimistic
  t.completed_at = done ? new Date().toISOString() : null;
  render();
  updateBadge();
  if (done && navigator.vibrate) navigator.vibrate(10);
  const saving = api('PATCH', `/v1/todos/${encodeURIComponent(t.id)}`, { done })
    .then((r) => replaceTodo(r.todo))
    .catch((e) => {
      Object.assign(t, before);
      handleError(e);
      throw e;
    });
  // Show Undo right away; if the save is still in flight, undo waits for it.
  if (done) {
    toast(`Done: ${t.title.length > 40 ? t.title.slice(0, 40) + '…' : t.title}`, async () => {
      const cur = state.todos.find((x) => x.id === t.id) || t;
      cur.done = false;
      cur.completed_at = null;
      render();
      updateBadge();
      try {
        await saving.catch(() => {});
        replaceTodo((await api('PATCH', `/v1/todos/${encodeURIComponent(t.id)}`, { done: false })).todo);
      } catch (e) {
        handleError(e);
      }
    });
  }
  await saving.catch(() => {});
}

async function createTodo(fields) {
  try {
    state.todos.push((await api('POST', '/v1/todos', fields)).todo);
    render();
  } catch (e) {
    handleError(e);
    throw e;
  }
}

function replaceTodo(todo) {
  const i = state.todos.findIndex((x) => x.id === todo.id);
  if (i >= 0) state.todos[i] = todo;
  render();
  updateBadge();
}

function handleError(e) {
  if (e instanceof AuthError) return signedOut('This phone was unpaired. Pair it again to keep getting updates.');
  const message = e.message;
  // A successful refresh clears the error, so the message is shown once the refresh has finished.
  Promise.resolve(refresh({ force: true })).finally(() => { state.error = message; softRender(); });
}

// ---- Snooze

function snoozeOptions(now = new Date()) {
  const opts = [{ label: '1 hour', at: new Date(now.getTime() + 3600000) }];
  const tonight = now < atHour(now, 19, 30) ? atHour(now, 20) : now < atHour(now, 21, 30) ? atHour(now, 22) : null;
  if (tonight) opts.push({ label: `Tonight · ${fmtTime(tonight)}`, at: tonight });
  const morning = atHour(addDays(now, 1), 8);
  opts.push({ label: `Tomorrow · ${fmtTime(morning)}`, at: morning });
  return opts;
}

async function snooze(todo, until) {
  try {
    replaceTodo((await api('PATCH', `/v1/todos/${encodeURIComponent(todo.id)}`, { snoozed_until: until ? until.toISOString() : null })).todo);
    toast(until ? `Snoozed until ${dueText(until)}` : 'Snooze cancelled', until ? () => snooze(todo, null) : null);
  } catch (e) {
    handleError(e);
  }
}

// ---- To-do editor (bottom sheet)

const editor = document.getElementById('editor');

function toLocalInput(d) {
  return `${localDate(d)}T${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
}

function defaultDeadline(now = new Date()) {
  return now.getHours() < 16 ? atHour(now, 17) : atHour(addDays(now, 1), 9);
}

function openEditor(todo) {
  const draft = {
    title: todo ? todo.title : '',
    notes: todo ? todo.notes || '' : '',
    hasDeadline: todo ? Boolean(todo.due_at) : false,
    due: todo && todo.due_at ? new Date(todo.due_at) : defaultDeadline(),
    priority: todo ? todo.priority : 'normal',
  };
  let saving = false;
  let error = null;

  const draw = () => {
    const now = new Date();
    const save = h('button', { class: 'save', type: 'submit', disabled: !draft.title.trim() || saving }, todo ? 'Save' : 'Add');
    const chip = (label, days, hour) => h('button', {
      type: 'button',
      onclick: () => {
        draft.due = atHour(addDays(startOfDay(new Date()), days), hour);
        draw();
      },
    }, label);
    const snoozed = todo && isSnoozed(todo, now);
    const sheet = h('form', {
      class: 'sheet', method: 'dialog',
      onsubmit: async (e) => {
        e.preventDefault();
        if (!draft.title.trim()) return;
        saving = true;
        error = null;
        draw();
        const fields = {
          title: draft.title.trim(),
          notes: draft.notes.trim() || null,
          due_at: draft.hasDeadline ? draft.due.toISOString() : null,
          priority: draft.priority,
        };
        try {
          if (todo) replaceTodo((await api('PATCH', `/v1/todos/${encodeURIComponent(todo.id)}`, fields)).todo);
          else await createTodo(fields);
          editor.close();
        } catch (err) {
          if (err instanceof AuthError) return editor.close(), signedOut();
          error = err.message;
          saving = false;
          draw();
        }
      },
    },
      h('div', { class: 'sheet-head' },
        h('button', { type: 'button', onclick: () => editor.close() }, 'Cancel'),
        h('h3', { id: 'editor-title' }, todo ? 'Edit To-Do' : 'New To-Do'),
        save),
      h('div', { class: 'form-group' },
        h('input', {
          type: 'text', class: 'title-input', placeholder: 'What needs doing?', maxlength: '300', value: draft.title, id: 'editor-name',
          'aria-label': 'Title',
          oninput: (e) => {
            draft.title = e.target.value;
            save.disabled = !draft.title.trim() || saving;
          },
        }),
        h('textarea', { rows: '3', placeholder: 'Notes', maxlength: '4000', 'aria-label': 'Notes', oninput: (e) => (draft.notes = e.target.value) }, draft.notes)),
      todo && todo.source === 'agent' ? h('div', { class: 'from-agent' }, icon('sparkles', 13), 'Added by Instinct') : null,
      todo && todo.due_at && !todo.done ? h('div', { class: `editor-countdown${new Date(todo.due_at) < now ? ' overdue' : ''}` }, icon('clock', 14), countdown(new Date(todo.due_at), now)) : null,
      todo && !todo.done ? [
        h('div', { class: 'section-label' }, snoozed ? `Snoozed until ${dueText(new Date(todo.snoozed_until), now)}` : 'Snooze'),
        h('div', { class: 'form-group' },
          h('div', { class: 'chips' },
            snoozeOptions(now).map((o) => h('button', { type: 'button', onclick: () => { editor.close(); snooze(todo, o.at); } }, icon('snooze', 13), ` ${o.label}`)),
            snoozed ? h('button', { type: 'button', class: 'chip-plain', onclick: () => { editor.close(); snooze(todo, null); } }, 'Unsnooze') : null)),
      ] : null,
      h('div', { class: 'section-label' }, 'Deadline'),
      h('div', { class: 'form-group' },
        h('label', { class: 'form-row' }, 'Has a deadline',
          h('input', { type: 'checkbox', class: 'switch', checked: draft.hasDeadline, onchange: (e) => { draft.hasDeadline = e.target.checked; draw(); } })),
        draft.hasDeadline ? [
          h('label', { class: 'form-row' }, 'Due',
            h('input', {
              type: 'datetime-local', value: toLocalInput(draft.due),
              onchange: (e) => { if (e.target.value) draft.due = new Date(e.target.value); },
            })),
          h('div', { class: 'chips' }, chip('Today 5 PM', 0, 17), chip('Tonight 9 PM', 0, 21), chip('Tomorrow 9 AM', 1, 9), chip('In a week', 7, 9)),
        ] : null),
      h('div', { class: 'section-label' }, 'Priority'),
      h('div', { class: 'form-group' },
        h('div', { class: 'prio-picker', role: 'group', 'aria-label': 'Priority' },
          ['low', 'normal', 'high', 'urgent'].map((p) => h('button', {
            type: 'button', 'aria-pressed': String(draft.priority === p), onclick: () => { draft.priority = p; draw(); },
          }, p[0].toUpperCase() + p.slice(1))))),
      error ? h('div', { class: 'error', role: 'alert' }, error) : null,
      todo ? h('button', {
        type: 'button', class: 'btn danger',
        onclick: async () => {
          if (!confirm(`Delete "${todo.title}"?`)) return;
          editor.close();
          state.todos = state.todos.filter((x) => x.id !== todo.id);
          render();
          try {
            await api('DELETE', `/v1/todos/${encodeURIComponent(todo.id)}`);
          } catch (e) {
            handleError(e);
          }
        },
      }, 'Delete To-Do') : null);
    editor.replaceChildren(sheet);
  };

  draw();
  editor.showModal();
  if (!todo) document.getElementById('editor-name').focus();
}

editor.addEventListener('close', () => setTimeout(() => renderPending && softRender(), 0));

editor.addEventListener('click', (e) => {
  if (e.target === editor) editor.close(); // tap the dimmed backdrop to dismiss
});

// ---- Week view

async function loadWeek(start) {
  state.weekStart = start;
  try {
    state.week = await api('GET', `/v1/week?start=${start}`);
    if (state.tab === 'week') render();
  } catch (e) {
    handleError(e);
  }
}

const DAY_START = 7, DAY_END = 23; // timeline window (hours)
const FREE_FROM = 8, FREE_TO = 22, FREE_MIN = 60; // free blocks: waking hours, at least an hour

function dayBlocks(day) {
  return day.schedule
    .filter((s) => !s.all_day && s.start)
    .map((s) => ({ s, start: new Date(s.start), end: s.end ? new Date(s.end) : new Date(new Date(s.start).getTime() + 3600000) }))
    .sort((a, b) => a.start - b.start);
}

function freeBlocks(date, blocks, now = new Date()) {
  const free = [];
  // Today: only time that's still ahead counts as free.
  let cursor = sameDay(date, now) && now > atHour(date, FREE_FROM) ? now : atHour(date, FREE_FROM);
  const stop = atHour(date, FREE_TO);
  for (const b of blocks) {
    if (b.start > cursor) free.push([cursor, b.start < stop ? b.start : stop]);
    if (b.end > cursor) cursor = b.end;
    if (cursor >= stop) break;
  }
  if (cursor < stop) free.push([cursor, stop]);
  return free.filter(([a, b]) => b - a >= FREE_MIN * 60000);
}

function timeline(date, blocks, free, now) {
  const t0 = atHour(date, DAY_START).getTime(), t1 = atHour(date, DAY_END).getTime();
  const pos = (from, to) => ({
    left: `${Math.max(0, ((from - t0) / (t1 - t0)) * 100)}%`,
    width: `${Math.max(1.2, ((Math.min(to, t1) - Math.max(from, t0)) / (t1 - t0)) * 100)}%`,
  });
  const bar = h('div', { class: 'timeline', 'aria-hidden': 'true' },
    free.map(([a, b]) => css(h('span', { class: 'tl-free' }), pos(a.getTime(), b.getTime()))),
    blocks.filter((b) => b.end.getTime() > t0 && b.start.getTime() < t1)
      .map((b) => css(h('span', { class: `tl-block cat-${catOf(b.s)}` }), pos(b.start.getTime(), b.end.getTime()))),
    sameDay(date, now) && now.getTime() > t0 && now.getTime() < t1
      ? css(h('span', { class: 'tl-now' }), { left: `${((now.getTime() - t0) / (t1 - t0)) * 100}%` }) : null);
  const ticks = h('div', { class: 'tl-ticks', 'aria-hidden': 'true' },
    [8, 12, 16, 20].map((hr) => css(h('span', null, hr === 12 ? '12p' : hr < 12 ? `${hr}a` : `${hr - 12}p`), { left: `${((hr - DAY_START) / (DAY_END - DAY_START)) * 100}%` })));
  return [bar, ticks];
}

function weekView() {
  const now = new Date();
  const w = state.week;
  const start = state.weekStart || localDate();
  const isThisWeek = start === localDate();
  const legend = h('div', { class: 'legend', 'aria-hidden': 'true' },
    ['class', 'shift', 'gig', 'other'].map((c) => h('span', null, h('i', { class: `cat-${c}` }), CATEGORIES[c] || 'Other')),
    h('span', null, h('i', { class: 'free' }), 'Free'));

  return h('div', { class: 'screen' },
    h('div', { class: 'topbar' },
      h('div', { class: 'week-nav' },
        h('button', { class: 'icon-btn', 'aria-label': 'Previous week', onclick: () => w && loadWeek(w.prev) }, icon('left', 20)),
        isThisWeek ? null : h('button', { class: 'link-btn small', onclick: () => loadWeek(localDate()) }, 'This week'),
        h('button', { class: 'icon-btn', 'aria-label': 'Next week', onclick: () => w && loadWeek(w.next) }, icon('right', 20))),
      liveIndicator()),
    h('h1', null, 'Week'),
    errorBanner(),
    legend,
    !w ? h('p', { class: 'muted' }, 'Loading…') : w.days.map((day) => {
      const date = parseLocalDate(day.date);
      const blocks = dayBlocks(day);
      const past = date < startOfDay(now);
      const free = past ? [] : freeBlocks(date, blocks, now);
      // One chronological list: events and free gaps interleaved.
      const rows = [
        ...blocks.map((b) => ({ at: b.start, kind: 'event', ...b })),
        ...free.map(([a, b]) => ({ at: a, kind: 'free', start: a, end: b })),
      ].sort((x, y) => x.at - y.at);
      const allDay = day.schedule.filter((s) => s.all_day);
      const today = sameDay(date, now);
      return h('section', { class: `week-day${today ? ' today' : ''}${past ? ' past' : ''}`, 'aria-label': date.toDateString() },
        h('div', { class: 'week-day-head' },
          h('b', null, date.toLocaleDateString([], { weekday: 'short', month: 'short', day: 'numeric' })),
          today ? h('span', { class: 'badge-now' }, 'TODAY') : null,
          h('span', { class: 'muted small' }, day.schedule.length ? `${day.schedule.length} item${day.schedule.length === 1 ? '' : 's'}` : 'Open day')),
        timeline(date, blocks, free, now),
        h('ul', { class: 'week-items' },
          allDay.map((s) => h('li', { class: `cat-${catOf(s)}` }, h('i'), h('span', { class: 'wi-time' }, 'All day'), h('span', { class: 'wi-title' }, s.title))),
          rows.map((r) => r.kind === 'free'
            ? h('li', { class: 'free' }, h('i'), h('span', { class: 'wi-time' }, `${fmtTime(r.start)}–${fmtTime(r.end)}`), h('span', { class: 'wi-title' }, `Free · ${span(r.end - r.start)}`))
            : h('li', { class: `cat-${catOf(r.s)}${r.end < now ? ' done' : ''}` },
              h('i'),
              h('span', { class: 'wi-time' }, `${fmtTime(r.start)}–${fmtTime(r.end)}`),
              h('span', { class: 'wi-title' }, r.s.title,
                catOf(r.s) === 'gig' && r.start > now ? h('em', null, ` · ${countdown(r.start, now, 'starts')}`) : null,
                r.s.leave_by && r.start > now && sameDay(r.start, now) ? h('em', null, ` · leave ${fmtTime(new Date(r.s.leave_by))}`) : null)))));
    }),
    w && !w.days.some((d) => d.schedule.length) ? h('p', { class: 'footnote' }, 'Instinct fills this in with your classes, shifts and gigs.') : null);
}

// ---- Location, distances and directions
//
// Your position is only read when you open the Map tab or tap "Use my location" (iOS asks first),
// stays on this phone, and is rounded to ~100 m before the bridge looks up nearby places.

const geo = { pos: null, status: 'idle', error: null };

function locate({ quiet = false, timeout = 12000 } = {}) {
  if (!('geolocation' in navigator)) {
    geo.status = 'error';
    geo.error = "This browser can't share your location.";
    return Promise.resolve(null);
  }
  geo.status = 'asking';
  if (!quiet) softRender();
  return new Promise((resolve) => {
    navigator.geolocation.getCurrentPosition(
      (p) => {
        geo.pos = { lat: p.coords.latitude, lon: p.coords.longitude, accuracy: p.coords.accuracy, at: Date.now() };
        geo.status = 'ok';
        geo.error = null;
        resolveSchedulePlaces();
        if (!quiet) softRender();
        resolve(geo.pos);
      },
      (err) => {
        geo.status = err.code === 1 ? 'denied' : 'error';
        geo.error = err.code === 1
          ? 'Location is off for Instinct. Turn it on in Settings → Privacy & Security → Location Services → Safari Websites.'
          : "Couldn't find your location. Try again outside or with Wi-Fi on.";
        if (!quiet) softRender();
        resolve(null);
      },
      { enableHighAccuracy: true, timeout, maximumAge: 60000 },
    );
  });
}

/** Only ask automatically if you've already allowed location (no surprise prompts). */
async function locateIfAllowed() {
  if (geo.pos && Date.now() - geo.pos.at < 120000) return geo.pos;
  try {
    const p = await navigator.permissions?.query({ name: 'geolocation' });
    if (p && p.state === 'granted') return locate({ quiet: true });
  } catch {}
  return null;
}

const usesMiles = /^en-(US|GB|LR|MM)/i.test(navigator.language || 'en-US');

function distanceM(a, b) {
  const R = 6371e3, rad = Math.PI / 180;
  const dLat = (b.lat - a.lat) * rad, dLon = (b.lon - a.lon) * rad;
  const x = Math.sin(dLat / 2) ** 2 + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(x));
}

function distText(m) {
  if (usesMiles) {
    const ft = m * 3.281;
    return ft < 700 ? `${Math.max(50, Math.round(ft / 50) * 50)} ft` : `${(m / 1609.34).toFixed(m < 16000 ? 1 : 0)} mi`;
  }
  return m < 950 ? `${Math.max(50, Math.round(m / 50) * 50)} m` : `${(m / 1000).toFixed(m < 10000 ? 1 : 0)} km`;
}

/** Rough travel time from straight-line distance (no routing service needed). */
function etaText(m) {
  const walkMin = Math.round((m * 1.25) / 1.35 / 60);
  if (walkMin <= 35) return `~${Math.max(1, walkMin)} min walk`;
  const driveMin = Math.round((m * 1.3) / 9 / 60 + 3);
  return `~${driveMin} min drive`;
}

const TRAVEL = { walk: { apple: 'w', google: 'walking', label: 'Walk' }, transit: { apple: 'r', google: 'transit', label: 'Transit' }, drive: { apple: 'd', google: 'driving', label: 'Drive' } };

function directionsUrl(dest, mode = store.get('travelMode', 'walk'), app = store.get('mapsApp', 'apple')) {
  const target = dest.lat != null && dest.lon != null ? `${dest.lat},${dest.lon}` : dest.address || dest.name;
  const t = TRAVEL[mode] || TRAVEL.walk;
  if (app === 'google') {
    return `https://www.google.com/maps/dir/?api=1&destination=${encodeURIComponent(target)}&travelmode=${t.google}`;
  }
  const name = dest.name ? `&q=${encodeURIComponent(dest.name)}` : '';
  return `https://maps.apple.com/?daddr=${encodeURIComponent(target)}&dirflg=${t.apple}${name}`;
}

function directionsLink(dest, label = 'Directions', mode) {
  return h('a', {
    class: 'dir-btn', href: directionsUrl(dest, mode), target: '_blank', rel: 'noopener noreferrer',
    onclick: (e) => e.stopPropagation(), 'aria-label': `${label} to ${dest.name || dest.address || 'destination'}`,
  }, icon('nav', 14), label);
}

/** "0.6 mi · ~12 min walk" from you, if your location is known. */
function fromYou(place) {
  if (!geo.pos || !place || place.lat == null) return null;
  const m = distanceM(geo.pos, place);
  return `${distText(m)} · ${etaText(m)}`;
}

// ---- Schedule locations -> coordinates (looked up once via the bridge, cached on the phone)

// Map (not a plain object) so names like "constructor" can't collide with built-ins.
const PLACE_TTL = 7 * 86400000;
const placeCache = new Map(Object.entries(store.get('placeCache3', {})).filter(([, v]) => v && Date.now() - v.at < PLACE_TTL));
const placeLookups = new Set();

/** Cache key = the place text + a rough area (~10 km), so moving cities doesn't reuse the old match. */
function placeKey(location, near) {
  return `${location.toLowerCase()}|${near ? `${near.lat.toFixed(1)},${near.lon.toFixed(1)}` : ''}`;
}
const placeNear = () => geo.pos || (state.settings && state.settings.home) || null;

function placeFor(item) {
  if (item.lat != null && item.lon != null) return { lat: item.lat, lon: item.lon, name: item.title, address: item.location };
  if (!item.location) return null;
  const hit = placeCache.get(placeKey(item.location, placeNear()));
  return hit && typeof hit.lat === 'number' && typeof hit.lon === 'number' ? { lat: hit.lat, lon: hit.lon, label: hit.label, name: item.title, address: item.location } : null;
}

function resolveSchedulePlaces() {
  const items = [...(state.today ? state.today.schedule : [])];
  // Without a rough idea of where you are, short names would match places anywhere in the world.
  const near = placeNear();
  if (!near) return;
  const pending = items.filter((s) => s.location && s.lat == null && !placeCache.has(placeKey(s.location, near)) && !placeLookups.has(placeKey(s.location, near)));
  if (!pending.length) return;
  (async () => {
    let changed = false;
    for (const s of pending.slice(0, 6)) {
      const key = placeKey(s.location, near);
      placeLookups.add(key);
      try {
        const q = new URLSearchParams({ q: s.location, near: `${near.lat.toFixed(2)},${near.lon.toFixed(2)}` });
        const { result } = await api('GET', `/v1/geocode?${q}`);
        const plausible = result && distanceM(near, result) < 80000;
        // "Not found" is only remembered for this session (placeLookups), never saved.
        if (plausible) {
          placeCache.set(key, { lat: result.lat, lon: result.lon, label: result.label, at: Date.now() });
          changed = true;
        }
      } catch {
        placeLookups.delete(key); // try again later
      }
    }
    if (changed) {
      store.set('placeCache3', Object.fromEntries([...placeCache].slice(-200)));
      softRender();
    }
  })();
}

// ---- Map tab (OpenStreetMap via Leaflet, loaded only when you open it)

const PLACE_CATS = [
  ['coffee', 'Coffee'], ['food', 'Food'], ['study', 'Study'], ['groceries', 'Groceries'], ['pharmacy', 'Pharmacy'],
  ['transit', 'Transit'], ['atm', 'ATM'], ['gas', 'Gas'], ['gym', 'Gym'], ['parking', 'Parking'],
];

const mapState = { el: null, map: null, layer: null, category: store.get('placeCat', 'coffee'), places: [], loading: false, error: null, selected: null, fitted: false };
let leafletReady = null;

function loadLeaflet() {
  if (window.L) return Promise.resolve();
  if (!leafletReady) {
    leafletReady = new Promise((resolve, reject) => {
      const link = h('link', { rel: 'stylesheet', href: '/vendor/leaflet.css' });
      const script = h('script', { src: '/vendor/leaflet.js' });
      script.addEventListener('load', resolve);
      script.addEventListener('error', () => { leafletReady = null; reject(new Error("Couldn't load the map. Check your connection.")); });
      document.head.append(link, script);
    });
  }
  return leafletReady;
}

/** The map lives in one element that's moved between renders, so it isn't rebuilt every refresh. */
function mapHost() {
  if (!mapState.el) mapState.el = h('div', { class: 'map-host', role: 'region', 'aria-label': 'Map' });
  return mapState.el;
}

function pinIcon(cls, text = '') {
  return window.L.divIcon({ className: `pin ${cls}`, html: String(text).replace(/[^0-9A-Za-z]/g, '').slice(0, 2), iconSize: [28, 28], iconAnchor: [14, 28], popupAnchor: [0, -26] });
}

function popupEl(title, sub, dest) {
  return h('div', { class: 'popup' }, h('b', null, title), sub ? h('div', { class: 'muted small' }, sub) : null, dest ? directionsLink(dest) : null);
}

async function afterMapRender() {
  try {
    await loadLeaflet();
  } catch (e) {
    if (mapState.error !== e.message) {
      mapState.error = e.message;
      softRender();
    }
    return;
  }
  const L = window.L;
  if (!mapState.map) {
    const start = geo.pos || (state.settings && state.settings.home) || null;
    mapState.map = L.map(mapState.el, { zoomControl: false, attributionControl: true, tap: true })
      .setView(start ? [start.lat, start.lon] : [39.5, -98.35], start ? 15 : 4);
    L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
      maxZoom: 19,
      // OpenStreetMap asks for a referrer; send only this site's origin, never the page path.
      referrerPolicy: 'strict-origin-when-cross-origin',
      attribution: '© OpenStreetMap contributors',
    }).addTo(mapState.map);
    mapState.map.attributionControl.setPrefix(false);
    mapState.layer = L.layerGroup().addTo(mapState.map);
    // Hold background redraws while you're panning or zooming.
    mapState.map.on('movestart zoomstart', () => (state.interacting = true));
    mapState.map.on('moveend zoomend', () => {
      state.interacting = false;
      if (renderPending) setTimeout(softRender, 300);
    });
  }
  mapState.map.invalidateSize();
  drawMarkers();
}

function markerKey() {
  const home = state.settings && state.settings.home;
  return JSON.stringify([
    geo.pos && [geo.pos.lat.toFixed(5), geo.pos.lon.toFixed(5), Math.round(geo.pos.accuracy || 0)],
    home && [home.lat, home.lon],
    remainingSchedule(new Date()).map((s) => { const p = placeFor(s); return p && [s.title, p.lat, p.lon]; }),
    mapState.places.map((p) => p.id),
    mapState.selected,
  ]);
}

function drawMarkers(force = false) {
  const L = window.L;
  if (!L || !mapState.layer) return;
  // Redrawing closes any popup you opened, so only do it when something on the map changed.
  const key = markerKey();
  if (!force && key === mapState.markerKey) return;
  mapState.markerKey = key;
  mapState.layer.clearLayers();
  const bounds = [];
  if (geo.pos) {
    L.circle([geo.pos.lat, geo.pos.lon], { radius: Math.min(geo.pos.accuracy || 30, 300), className: 'you-accuracy', stroke: false }).addTo(mapState.layer);
    L.circleMarker([geo.pos.lat, geo.pos.lon], { radius: 8, className: 'you-dot', weight: 3 }).addTo(mapState.layer).bindTooltip('You');
    bounds.push([geo.pos.lat, geo.pos.lon]);
  }
  const home = state.settings && state.settings.home;
  if (home) {
    L.marker([home.lat, home.lon], { icon: pinIcon('pin-home', 'H'), title: 'Home' }).addTo(mapState.layer)
      .bindPopup(popupEl('Home', home.label, { ...home, name: 'Home' }));
  }
  remainingSchedule(new Date()).forEach((s, i) => {
    const p = placeFor(s);
    if (!p) return;
    L.marker([p.lat, p.lon], { icon: pinIcon(`pin-event cat-${catOf(s)}`, i + 1), title: s.title }).addTo(mapState.layer)
      .bindPopup(popupEl(s.title, [s.start ? fmtTime(new Date(s.start)) : null, s.location].filter(Boolean).join(' · '), p));
    bounds.push([p.lat, p.lon]);
  });
  mapState.places.forEach((pl) => {
    const m = L.marker([pl.lat, pl.lon], { icon: pinIcon(`pin-place${mapState.selected === pl.id ? ' selected' : ''}`), title: pl.name }).addTo(mapState.layer)
      .bindPopup(popupEl(pl.name, [fromYou(pl), pl.opening_hours].filter(Boolean).join(' · '), pl));
    if (mapState.selected === pl.id) setTimeout(() => m.openPopup(), 0);
    bounds.push([pl.lat, pl.lon]);
  });
  if (!mapState.fitted && bounds.length) {
    mapState.fitted = true;
    if (bounds.length === 1) mapState.map.setView(bounds[0], 15);
    else mapState.map.fitBounds(bounds, { padding: [30, 30], maxZoom: 16 });
  }
}

let nearbySeq = 0;
async function loadNearby(category = mapState.category) {
  mapState.category = category;
  store.set('placeCat', category);
  mapState.error = null;
  const pos = geo.pos || (await locate());
  if (!pos) {
    mapState.error = geo.error;
    return softRender();
  }
  const mySeq = ++nearbySeq;
  mapState.loading = true;
  mapState.selected = null;
  softRender();
  try {
    const q = new URLSearchParams({ lat: pos.lat.toFixed(5), lon: pos.lon.toFixed(5), category, radius: '1500' });
    const places = (await withTimeout(api('GET', `/v1/places/nearby?${q}`), 30000, "The map service is taking too long. Try again in a minute.")).places;
    if (mySeq !== nearbySeq) return; // a newer category was asked for while this one was loading
    mapState.places = places;
    mapState.fitted = false;
  } catch (e) {
    if (e instanceof AuthError) return signedOut();
    if (mySeq !== nearbySeq) return;
    mapState.error = e.message;
  }
  mapState.loading = false;
  softRender();
}

function mapView() {
  const now = new Date();
  const home = state.settings && state.settings.home;
  const todayPlaces = remainingSchedule(now).filter((s) => s.location || s.lat != null);
  const catLabel = (PLACE_CATS.find(([id]) => id === mapState.category) || [, 'Places'])[1];
  return h('div', { class: 'screen map-screen' },
    h('div', { class: 'topbar' }, h('p', { class: 'eyebrow' }, 'Around you'), liveIndicator()),
    h('h1', null, 'Map'),
    errorBanner(),
    h('div', { class: 'map-wrap' },
      mapHost(),
      h('button', {
        class: `map-locate${geo.status === 'asking' ? ' busy' : ''}`, 'aria-label': 'Center on my location',
        onclick: async () => {
          const p = await locate();
          if (p && mapState.map) mapState.map.setView([p.lat, p.lon], 16);
        },
      }, icon('locate', 20))),
    geo.error && geo.status !== 'ok' ? h('div', { class: 'error', role: 'alert' }, icon('locate', 16), h('span', null, geo.error)) : null,
    !geo.pos && geo.status !== 'denied'
      ? h('button', { class: 'btn secondary', onclick: () => loadNearby() }, icon('locate', 18), ' Use my location')
      : null,

    home ? h('div', { class: 'home-row' },
      h('div', null, h('b', null, 'Home'), h('span', { class: 'muted small' }, [fromYou(home), home.label].filter(Boolean).join(' · '))),
      directionsLink({ ...home, name: 'Home' }, 'Go home', 'transit'))
      : h('button', { class: 'link-btn small', onclick: () => go('settings') }, icon('home', 14), ' Set your home address'),

    todayPlaces.length ? [
      h('h2', null, icon('calendar', 20), 'Today’s places'),
      h('div', { class: 'card' }, todayPlaces.map((s, i) => {
        const p = placeFor(s);
        const start = s.start ? new Date(s.start) : null;
        return h('div', { class: 'row place-row' },
          h('span', { class: `pin-num cat-${catOf(s)}` }, i + 1),
          h('div', { class: 'main' },
            h('div', { class: 'title' }, s.title),
            h('div', { class: 'meta' },
              start ? h('span', null, icon('clock', 12), fmtTime(start)) : null,
              s.leave_by ? h('span', { class: 'leave-meta' }, icon('nav', 12), `Leave ${fmtTime(new Date(s.leave_by))}`) : null,
              p && fromYou(p) ? h('span', null, fromYou(p)) : null),
            s.location ? h('div', { class: 'notes' }, s.location) : null),
          directionsLink(p || { address: s.location, name: s.title }, 'Go'));
      })),
    ] : null,

    h('h2', null, icon('pin', 20), 'Nearby'),
    h('div', { class: 'chips cat-chips', role: 'group', 'aria-label': 'Place type' },
      PLACE_CATS.map(([id, label]) => h('button', {
        type: 'button', 'aria-pressed': String(mapState.category === id && mapState.places.length > 0),
        class: mapState.category === id ? 'on' : '', onclick: () => loadNearby(id),
      }, label))),
    mapState.loading ? h('p', { class: 'muted' }, `Finding ${catLabel.toLowerCase()} near you…`) : null,
    mapState.error ? h('div', { class: 'error' }, icon('alert', 16), h('span', null, mapState.error), h('button', { class: 'link-btn small', onclick: () => { mapState.error = null; leafletReady = null; loadNearby(); } }, 'Try again')) : null,
    !mapState.loading && mapState.places.length
      ? h('div', { class: 'card' }, mapState.places.slice(0, 15).map((pl) => h('div', {
        class: `row place-row${mapState.selected === pl.id ? ' selected' : ''}`, role: 'button', tabindex: '0',
        onkeydown: (e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); e.currentTarget.click(); } },
        onclick: () => {
          mapState.selected = pl.id;
          if (mapState.map) mapState.map.setView([pl.lat, pl.lon], 17);
          drawMarkers();
          window.scrollTo({ top: 0, behavior: 'smooth' });
        },
      },
        h('div', { class: 'main' },
          h('div', { class: 'title' }, pl.name),
          h('div', { class: 'meta' }, h('span', null, `${distText(pl.distance_m)} · ${etaText(pl.distance_m)}`), pl.opening_hours ? h('span', null, icon('clock', 12), pl.opening_hours) : null),
          pl.address ? h('div', { class: 'notes' }, pl.address) : null),
        directionsLink(pl, 'Go'))))
      : !mapState.loading && geo.pos && !mapState.error ? h('p', { class: 'muted' }, `Pick a category to see what's near you.`) : null,
    h('p', { class: 'footnote' }, 'Map data © OpenStreetMap contributors. Your location stays on this phone; nearby searches use a rounded position (about 100 m).'));
}

// ---- Smart quick capture: "call mom tomorrow 5pm" -> title + deadline

const WEEKDAYS = ['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];

const TIME_RE = String.raw`(?:(?:at|by|@)\s*)?(?:noon|midnight|\d{1,2}(?::\d{2})?\s*(?:am|pm)|\d{1,2}:\d{2})|(?:at|by|@)\s*\d{1,2}(?::\d{2})?`;

function parseWhen(text, now = new Date()) {
  let s = ` ${text} `;
  let dayOffset = null, hour = null, minute = 0, rel = null, found = false;
  const take = (re, fn) => {
    const m = s.match(re);
    if (!m) return false;
    if (fn(m) === false) return false;
    found = true;
    s = s.replace(m[0], ' ');
    return true;
  };
  // A day word only counts as a date when it's used like one: after on/by/due/this/next/until,
  // at the very end, or right next to a time. "Monday meeting notes" and "SAT prep" stay text.
  const datey = (m) => {
    const before = s.slice(0, m.index).trimEnd();
    const after = s.slice(m.index + m[0].length);
    return Boolean(m[1]) || !after.trim() || new RegExp(String.raw`^\s*(?:${TIME_RE})(?=\s)`, 'i').test(after) || new RegExp(String.raw`(?:${TIME_RE})$`, 'i').test(before);
  };
  take(/\s(?:in)\s+(\d{1,3})\s*(m|mins?|minutes?|h|hrs?|hours?|d|days?)(?=\s)/i, (m) => {
    const n = Number(m[1]);
    const u = m[2][0].toLowerCase();
    rel = n * (u === 'm' ? 60000 : u === 'h' ? 3600000 : 86400000);
  });
  take(/\s(by\s+|due\s+|until\s+)?(today|tonight|tomorrow|tmrw|tmr)(?=\s)/i, (m) => {
    const w = m[2].toLowerCase();
    // "tomorrow"/"tonight" are unambiguous anywhere; "today" needs to look like a date.
    if (w === 'today' && !datey(m)) return false;
    dayOffset = w === 'today' || w === 'tonight' ? 0 : 1;
    if (w === 'tonight') hour = 21;
  });
  take(/\s(on\s+|this\s+|next\s+|by\s+|due\s+|until\s+)?(sun|mon|tue|tues|wed|thu|thur|thurs|fri|sat)(?:day|nesday|sday|urday)?(?=\s)/i, (m) => {
    if (!datey(m)) return false;
    const idx = WEEKDAYS.indexOf(m[2].slice(0, 3).toLowerCase());
    let diff = (idx - now.getDay() + 7) % 7;
    const prefix = (m[1] || '').trim().toLowerCase();
    if (diff === 0 && prefix !== 'this') diff = 7; // "fri" on a Friday = next week; "this fri" = today
    dayOffset = diff;
  });
  take(/\s(?:at\s+|by\s+|@\s*)?(noon|midnight)(?=\s)/i, (m) => {
    const noon = m[1].toLowerCase() === 'noon';
    hour = noon ? 12 : 23;
    minute = noon ? 0 : 59;
  });
  // "5pm", "5:30 pm", "at 5", "by 17:00" — bare numbers need "at"/"by" or am/pm so "chapter 3" stays text.
  take(/\s(?:(?:at|by|@)\s*)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?=\s)|\s(?:at|by|@)\s*(\d{1,2})(?::(\d{2}))?(?=\s)|\s(\d{1,2}):(\d{2})(?=\s)/i, (m) => {
    let hh = Number(m[1] ?? m[4] ?? m[6]);
    const mm = Number(m[2] ?? m[5] ?? m[7] ?? 0);
    const ap = m[3] ? m[3][0].toLowerCase() : null;
    if (ap && (hh < 1 || hh > 12)) return false;
    if (ap === 'p' && hh < 12) hh += 12;
    if (ap === 'a' && hh === 12) hh = 0;
    if (!ap && m[4] !== undefined && hh >= 1 && hh <= 7) hh += 12; // "at 5" usually means 5 PM
    if (hh > 23 || mm > 59) return false;
    hour = hh;
    minute = mm;
  });
  if (!found) return null;
  const title = s.replace(/\s+(by|due|on|at|@|until)\s*$/i, ' ').replace(/\s{2,}/g, ' ').trim();
  if (!title) return null;
  let due;
  if (rel !== null) due = new Date(now.getTime() + rel);
  else {
    if (hour === null && dayOffset === null) return null;
    due = atHour(addDays(startOfDay(now), dayOffset ?? 0), hour ?? 17, hour === null ? 0 : minute);
    if (dayOffset === null && due <= now) due = addDays(due, 1); // "5pm" after 5pm -> tomorrow
  }
  return { title, due, past: due <= now };
}

// ---- Settings

async function loadSettings() {
  try {
    loadDevices();
    const [settings, device] = await Promise.all([api('GET', '/v1/settings'), api('GET', '/v1/device')]);
    state.settings = settings;
    state.device = device;
    await checkPush();
    if (state.tab === 'settings') render();
  } catch (e) {
    handleError(e);
  }
}

async function saveSettings(patch) {
  try {
    state.settings = await api('PUT', '/v1/settings', patch);
    render();
  } catch (e) {
    handleError(e);
  }
}

async function checkPush() {
  state.push.permission = typeof Notification !== 'undefined' ? Notification.permission : 'unsupported';
  if (!state.push.supported) return;
  const reg = await navigator.serviceWorker.ready;
  const sub = await reg.pushManager.getSubscription();
  state.push.subscribed = Boolean(sub) && state.push.permission === 'granted';
  // Re-register with the bridge in case it dropped the subscription.
  if (sub && state.push.subscribed) api('POST', '/v1/push/subscribe', sub.toJSON()).catch(() => {});
}

function b64urlToBytes(s) {
  const b64 = s.replace(/-/g, '+').replace(/_/g, '/');
  return Uint8Array.from(atob(b64 + '='.repeat((4 - (b64.length % 4)) % 4)), (c) => c.charCodeAt(0));
}

const withTimeout = (promise, ms, message) =>
  Promise.race([promise, new Promise((_, reject) => setTimeout(() => reject(new Error(message)), ms))]);

async function enablePush() {
  state.push.message = null;
  state.push.busy = true;
  render();
  try {
    if (!state.push.supported) {
      throw new Error(isIOS && !isStandalone
        ? 'On iPhone, notifications work once Instinct is added to your Home Screen. Open it from there.'
        : "This browser doesn't support push notifications.");
    }
    // Ask first, before any network call: iOS only shows the prompt straight after the tap.
    const permission = await Notification.requestPermission();
    state.push.permission = permission;
    if (permission === 'denied') throw new Error('Notifications are blocked. Turn them on in Settings → Notifications → Instinct.');
    if (permission !== 'granted') throw new Error('Tap "Turn on notifications" again and choose Allow.');
    const config = await api('GET', '/v1/push/config');
    if (!config.available) throw new Error('Push is not set up on the bridge yet (run npm run secrets:prod).');
    const reg = await withTimeout(navigator.serviceWorker.ready, 15000, "Instinct's background service didn't start. Close the app and open it again.");
    const sub = (await reg.pushManager.getSubscription()) ||
      (await withTimeout(
        reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: b64urlToBytes(config.vapid_public_key) }),
        20000,
        "Couldn't reach Apple's push service. Check your internet connection and try again.",
      ));
    await api('POST', '/v1/push/subscribe', sub.toJSON());
    state.push.subscribed = true;
    state.push.message = 'Notifications are on.';
  } catch (e) {
    if (e instanceof AuthError) return signedOut();
    state.push.message = e.message;
  }
  state.push.busy = false;
  render();
}

function settingsView() {
  const s = state.settings;
  const push = state.push;
  const q = s && s.quiet_hours;
  const pushStatus = push.subscribed ? h('span', { class: 'ok' }, 'On') : push.permission === 'denied' ? 'Blocked' : 'Off';
  const timeInput = (key, label) => h('input', {
    type: 'time', value: q[key], 'aria-label': label, disabled: !q.enabled,
    onchange: (e) => e.target.value && saveSettings({ quiet_hours: { [key]: e.target.value } }),
  });
  return h('div', { class: 'screen' },
    h('div', { class: 'topbar' }, h('span'), liveIndicator()),
    h('h1', null, 'Settings'),
    errorBanner(),

    h('div', { class: 'section-label' }, 'Notifications'),
    h('div', { class: 'list' },
      h('div', { class: 'item' }, 'Push notifications', h('span', { class: 'value' }, pushStatus)),
      h('label', { class: 'item' }, 'Remind me',
        s ? h('select', {
          'aria-label': 'Reminder time',
          onchange: (e) => saveSettings({ reminder_lead_minutes: Number(e.target.value) }),
        }, s.reminder_lead_options.map((m) => h('option', { value: String(m), selected: m === s.reminder_lead_minutes }, leadLabel(m))))
          : h('span', { class: 'value' }, '…'))),
    h('p', { class: 'footnote' }, "You'll get a push for urgent updates from Instinct and before each deadline. Notification content is end-to-end encrypted to this phone."),
    push.message ? h('p', { class: 'footnote' }, push.message) : null,
    h('div', { class: 'spacer' }),
    !push.subscribed
      ? h('button', { class: 'btn', onclick: enablePush, disabled: Boolean(push.busy) }, push.busy ? 'Turning on…' : 'Turn on notifications')
      : h('button', {
        class: 'btn secondary',
        onclick: async () => {
          try {
            const r = await api('POST', '/v1/push/test');
            state.push.message = r.sent ? 'Test sent. It should arrive in a few seconds.' : 'No subscriptions reached. Try turning notifications on again.';
          } catch (e) {
            state.push.message = e.message;
          }
          render();
        },
      }, 'Send a test notification'),

    h('div', { class: 'section-label' }, 'Quiet hours'),
    q ? h('div', { class: 'list' },
      h('label', { class: 'item' }, h('span', null, icon('moon', 16), ' Quiet hours'),
        h('input', { type: 'checkbox', class: 'switch', checked: q.enabled, onchange: (e) => saveSettings({ quiet_hours: { enabled: e.target.checked } }) })),
      h('label', { class: 'item' }, 'From', timeInput('start', 'Quiet hours start')),
      h('label', { class: 'item' }, 'Until', timeInput('end', 'Quiet hours end')))
      : h('div', { class: 'list' }, h('div', { class: 'item muted' }, '…')),
    h('p', { class: 'footnote' }, 'Only urgent updates (and replies to your requests) make a sound. On iPhone, everything else waits and arrives as one summary when quiet hours end.',
      s && s.quiet_hours_now ? ' Quiet hours are on right now.' : ''),

    h('div', { class: 'section-label' }, 'Display'),
    h('div', { class: 'list' },
      h('label', { class: 'item' }, h('span', null, icon('target', 16), ' Focus mode'),
        h('input', { type: 'checkbox', class: 'switch', checked: state.focus, onchange: (e) => { state.focus = e.target.checked; store.set('focus', state.focus); render(); } }))),
    h('p', { class: 'footnote' }, 'Shows only the next thing due and the rest of today on the Today screen.'),

    h('div', { class: 'section-label' }, 'Places & directions'),
    homeForm(s),
    h('div', { class: 'list' },
      h('label', { class: 'item' }, 'Directions in',
        h('select', { 'aria-label': 'Maps app', onchange: (e) => { store.set('mapsApp', e.target.value); render(); } },
          [['apple', 'Apple Maps'], ['google', 'Google Maps']].map(([v, l]) => h('option', { value: v, selected: store.get('mapsApp', 'apple') === v }, l)))),
      h('label', { class: 'item' }, 'Usually I',
        h('select', { 'aria-label': 'Travel mode', onchange: (e) => { store.set('travelMode', e.target.value); render(); } },
          Object.entries(TRAVEL).map(([v, t]) => h('option', { value: v, selected: store.get('travelMode', 'walk') === v }, t.label)))),
      h('label', { class: 'item' }, h('span', null, icon('locate', 16), ' Share location with Get me home'),
        h('input', { type: 'checkbox', class: 'switch', checked: store.get('shareRideLocation', true), onchange: (e) => { store.set('shareRideLocation', e.target.checked); render(); } }))),
    h('p', { class: 'footnote' }, 'Your home address helps Instinct get you home and gives you one-tap directions. Your location is only sent when you tap Get me home (if the switch is on).'),

    h('div', { class: 'section-label' }, 'Apple Watch & widgets'),
    watchPairForm(),
    devicesList(),
    h('p', { class: 'footnote' }, 'Open Instinct on your watch: it shows an 8-character code. Enter it here to connect the watch. Each watch gets its own key.'),

    h('div', { class: 'section-label' }, 'Connection'),
    h('div', { class: 'list' },
      h('div', { class: 'item' }, 'Bridge', h('span', { class: 'value' }, location.host)),
      h('div', { class: 'item' }, 'This device', h('span', { class: 'value' }, state.device ? state.device.name : '…')),
      h('div', { class: 'item' }, 'Last sync', h('span', { class: 'value' }, state.lastSynced ? new Date(state.lastSynced).toLocaleTimeString() : '—')),
      h('div', { class: 'item' }, 'Security', h('span', { class: 'value ok' }, location.protocol === 'https:' ? 'HTTPS · private key' : 'Local test'))),
    h('p', { class: 'footnote' }, "This phone's key lives in a secure cookie that page scripts can't read, and only works with this bridge."),

    h('div', { class: 'section-label' }, ' '),
    h('button', {
      class: 'btn danger',
      onclick: async () => {
        if (!confirm('Unpair this phone? You’ll need a new pairing code to reconnect.')) return;
        // Local push subscription is best effort (the bridge drops dead ones itself); a hung service worker must not block this.
        if (state.push.supported) {
          try {
            const reg = await withTimeout(navigator.serviceWorker.ready, 5000, 'no service worker');
            const sub = await reg.pushManager.getSubscription();
            if (sub) await sub.unsubscribe();
          } catch {}
        }
        let serverError = null;
        try {
          await api('DELETE', '/v1/device');
        } catch (err) {
          if (!(err instanceof AuthError)) serverError = err.message;
        }
        // Never hide a failed server-side removal: the phone is unpaired here either way, but say so.
        signedOut(serverError ? "Removed from this phone, but the bridge couldn't be reached. Remove it under Paired devices on another device to be sure." : undefined);
      },
    }, 'Unpair this phone'));
}

const homeEdit = { address: null, busy: false, message: null };

function homeForm(s) {
  const home = s && s.home;
  if (home && homeEdit.address === null) {
    return h('div', { class: 'list' },
      h('div', { class: 'item' }, h('span', null, icon('home', 16), ' Home'), h('span', { class: 'value' }, home.label)),
      h('div', { class: 'item' },
        h('button', { class: 'link-btn small', onclick: () => { homeEdit.address = home.address; render(); } }, 'Change'),
        h('button', {
          class: 'link-btn small danger-text',
          onclick: async () => {
            if (!confirm('Remove your home address?')) return;
            await saveSettings({ home: null });
          },
        }, 'Remove')));
  }
  return h('form', {
    class: 'list',
    onsubmit: async (e) => {
      e.preventDefault();
      const address = (homeEdit.address || '').trim();
      if (!address || homeEdit.busy) return;
      homeEdit.busy = true;
      homeEdit.message = null;
      render();
      try {
        state.settings = await api('PUT', '/v1/settings', { home: { address } });
        Object.assign(homeEdit, { address: null, message: null });
      } catch (err) {
        if (err instanceof AuthError) return signedOut();
        homeEdit.message = err.message;
      }
      homeEdit.busy = false;
      render();
    },
  },
    h('div', { class: 'item' },
      h('input', {
        id: 'home-address', class: 'text-input', type: 'text', autocomplete: 'street-address', placeholder: 'Home address',
        value: homeEdit.address || '', 'aria-label': 'Home address', maxlength: '200',
        oninput: (e) => (homeEdit.address = e.target.value),
      }),
      h('button', { type: 'submit', class: 'link-btn', disabled: homeEdit.busy }, homeEdit.busy ? 'Finding…' : 'Save')),
    homeEdit.message ? h('div', { class: 'item danger-text small' }, homeEdit.message) : null);
}

const watchPair = { code: '', busy: false, message: null, ok: false };
const devicesState = { list: null };

async function loadDevices() {
  try {
    devicesState.list = (await api('GET', '/v1/devices')).devices;
    if (state.tab === 'settings') softRender();
  } catch {}
}

/** Everything that has access, so you can spot and remove something you don't recognise. */
function devicesList() {
  if (!devicesState.list) return null;
  return [
    h('div', { class: 'section-label' }, 'Paired devices'),
    h('div', { class: 'list' }, devicesState.list.map((d) => h('div', { class: 'item' },
      h('span', null, d.name, d.this_device ? h('span', { class: 'muted small' }, ' · this phone') : null,
        h('span', { class: 'muted small device-seen' }, d.last_seen_at ? ` · active ${ago(new Date(d.last_seen_at))}` : '')),
      d.this_device ? null : h('button', {
        class: 'link-btn small danger-text',
        onclick: async () => {
          if (!confirm(`Remove "${d.name}"? It will stop working immediately.`)) return;
          try {
            await api('DELETE', `/v1/devices/${encodeURIComponent(d.id)}`);
            toast(`Removed ${d.name}`);
          } catch (e) {
            handleError(e);
          }
          loadDevices();
        },
      }, 'Remove')))),
  ];
}

function watchPairForm() {
  const valid = watchPair.code.replace(/[^a-z0-9]/gi, '').length === 8;
  return h('form', {
    class: 'list watch-pair',
    onsubmit: async (e) => {
      e.preventDefault();
      if (!valid || watchPair.busy) return;
      watchPair.busy = true;
      watchPair.message = null;
      render();
      try {
        // Show what you're about to connect before giving it access.
        const who = await api('POST', '/v1/watch/pair/lookup', { code: watchPair.code });
        const ok = confirm(`Connect "${who.device_name}" (requested ${ago(new Date(who.requested_at))})?\n\nOnly approve a code shown on your own watch or iPhone. It will be able to see your schedule, to-dos and updates.`);
        if (!ok) {
          Object.assign(watchPair, { busy: false, message: 'Not connected.' });
          return render();
        }
        const r = await api('POST', '/v1/watch/pair/approve', { code: watchPair.code });
        Object.assign(watchPair, { code: '', ok: true, message: `${r.device_name} connected. It will finish setting up in a few seconds.` });
        loadDevices();
      } catch (err) {
        if (err instanceof AuthError) return signedOut();
        Object.assign(watchPair, { ok: false, message: err.message });
      }
      watchPair.busy = false;
      render();
    },
  },
    h('div', { class: 'item' },
      h('input', {
        id: 'watch-code', class: 'watch-code', placeholder: 'ABCD-EFGH', maxlength: '9', autocomplete: 'off', autocapitalize: 'characters', spellcheck: 'false',
        value: watchPair.code, 'aria-label': 'Code shown on your watch',
        oninput: (e) => {
          const was = watchPair.code.replace(/[^a-z0-9]/gi, '').length === 8;
          watchPair.code = e.target.value;
          if (was !== (watchPair.code.replace(/[^a-z0-9]/gi, '').length === 8)) render();
        },
      }),
      h('button', { type: 'submit', class: 'link-btn', disabled: !valid || watchPair.busy }, watchPair.busy ? 'Pairing…' : 'Pair watch')),
    watchPair.message ? h('div', { class: `item ${watchPair.ok ? 'ok' : 'danger-text'}` }, watchPair.message) : null);
}

function leadLabel(m) {
  return { 0: 'Only at the deadline', 15: '15 minutes before', 60: '1 hour before', 180: '3 hours before', 1440: '1 day before' }[m] || `${m} min before`;
}

// ---- Install + pairing

function installView() {
  return h('div', { class: 'onboard' },
    h('img', { class: 'logo', src: '/icon-180.png', alt: '' }),
    h('h1', null, 'Add Instinct to your Home Screen'),
    h('p', null, 'It works like a regular app, with notifications, and costs nothing.'),
    h('div', { class: 'steps' }, h('ol', null,
      h('li', null, h('span', { class: 'n' }, '1'), h('span', null, 'Tap ', h('b', null, 'Share'), ' in Safari (on newer iOS it’s in the ', h('b', null, '☰'), ' or ', h('b', null, '•••'), ' menu)'), icon('share', 20)),
      h('li', null, h('span', { class: 'n' }, '2'), h('span', null, 'Tap ', h('b', null, 'View More'), ' if needed, then ', h('b', null, 'Add to Home Screen')), icon('square_plus', 20)),
      h('li', null, h('span', { class: 'n' }, '3'), h('span', null, 'Open ', h('b', null, 'Instinct'), ' from your Home Screen and pair it')))),
    h('button', { class: 'link-btn', onclick: () => { state.phase = 'pair'; render(); } }, 'Continue in Safari instead'),
    h('p', { class: 'footnote' }, 'Pair from the Home Screen app: it keeps its own secure storage, separate from Safari.'));
}

function pairView() {
  let code = '';
  let busy = false;
  const button = h('button', { class: 'btn', type: 'submit', disabled: true }, 'Pair this phone');
  const input = h('input', {
    id: 'pair-code', inputmode: 'text', autocomplete: 'one-time-code', autocapitalize: 'characters', spellcheck: 'false',
    placeholder: 'XXXXX-XXXXX', maxlength: '20', 'aria-label': 'Pairing code',
    oninput: (e) => {
      code = e.target.value;
      button.disabled = busy || code.replace(/[^a-z0-9]/gi, '').length !== 10;
    },
  });
  const error = h('div', { class: 'error', role: 'alert', hidden: !state.error }, state.error || '');

  return h('form', {
    class: 'onboard',
    onsubmit: async (e) => {
      e.preventDefault();
      busy = true;
      button.disabled = true;
      button.textContent = 'Pairing…';
      try {
        const name = isIOS ? 'iPhone (web app)' : 'Browser';
        await api('POST', '/v1/pair', { code, device_name: name, client: 'web' });
        state.error = null;
        await startApp();
        if (state.push.supported && (!isIOS || isStandalone)) {
          state.tab = 'settings';
          state.push.message = 'Paired! Turn on notifications to get alerts and deadline reminders.';
          loadSettings();
        }
      } catch (err) {
        error.hidden = false;
        error.textContent = err.message;
        busy = false;
        button.textContent = 'Pair this phone';
        button.disabled = false;
      }
    },
  },
    h('img', { class: 'logo', src: '/icon-180.png', alt: '' }),
    h('h1', null, 'Connect to Instinct'),
    h('p', null, 'Pair this phone so your agent can send you live updates and to-dos.'),
    h('div', { class: 'field' }, h('label', { for: 'pair-code' }, 'Pairing code'), input),
    h('p', { class: 'footnote' }, 'Get a code by running ', h('b', null, 'npm run pair'), ' in the bridge folder on your computer. Codes work once and expire after 10 minutes.'),
    error,
    h('div', { class: 'section-label' }, ' '),
    button,
    h('div', { class: 'secure' }, icon('lock', 16), h('span', null, `${location.protocol === 'https:' ? 'Encrypted over HTTPS' : 'Local test connection'} to ${location.host}. This phone gets its own private key that can be revoked at any time.`)));
}

// ---------------------------------------------------------------- startup

async function startApp() {
  state.phase = 'app';
  render();
  api('GET', '/v1/settings').then((st) => { state.settings = st; softRender(); }).catch(() => {});
  await refresh({ force: true });
  if (state.tab === 'week') loadWeek(state.weekStart || localDate());
  if (state.tab === 'settings') loadSettings();
}

let pollTimer = null;
function startPolling() {
  clearInterval(pollTimer);
  pollTimer = setInterval(() => document.visibilityState === 'visible' && refresh(), 20000);
  // Countdowns and "x min ago" stay current between polls.
  setInterval(() => {
    if (state.phase === 'app' && document.visibilityState === 'visible') softRender();
  }, 30000);
  // Catch up on anything that arrived while you were typing.
  root.addEventListener('focusout', () => setTimeout(() => renderPending && !isTyping() && softRender(), 50));
}

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState === 'visible') retryIfStuck();
});

if ('serviceWorker' in navigator) {
  navigator.serviceWorker.register('/sw.js').catch(() => {});
  navigator.serviceWorker.addEventListener('message', (e) => {
    if (e.data && e.data.type === 'refresh') refresh();
    // Only switch tabs inside the app; never redraw the pairing screen (it would wipe a half-typed code).
    if (e.data && e.data.type === 'open' && e.data.native) openNative(e.data.native);
    if (e.data && e.data.type === 'open' && state.phase === 'app') go(e.data.tab);
  });
}

// ---- Opening animation: plays on launch, then gets out of the way once the app is ready.
const SPLASH_START = typeof performance !== 'undefined' ? performance.now() : 0;
function hideSplash() {
  const el = document.getElementById('splash');
  if (!el || !el.classList || el.dataset.out) return;
  el.dataset.out = '1';
  const elapsed = (typeof performance !== 'undefined' ? performance.now() : 0) - SPLASH_START;
  setTimeout(() => {
    el.classList.add('out');
    setTimeout(() => el.remove && el.remove(), 700);
  }, Math.max(0, 1600 - elapsed));
}
setTimeout(hideSplash, 3500); // never block the app, even if the network is slow

async function boot() {
  try {
    state.device = await api('GET', '/v1/device');
    await startApp();
  } catch (e) {
    // The bridge rejected this phone: clear what it kept (schedule, to-dos, notes) rather than showing it offline.
    if (e instanceof AuthError) return signedOut('This phone was unpaired. Pair it again to keep getting updates.');
    if (store.get('paired', false)) {
      // Offline or the bridge is down, but this phone is paired: open the app with the last data.
      const snap = store.get('snapshot', null);
      if (snap) Object.assign(state, { today: snap.today, todos: snap.todos || [], actions: snap.actions || [], notes: snap.notes || [], lastSynced: 0 });
      state.phase = 'app';
      state.error = `You're offline${snap ? ` — showing what was there ${ago(new Date(snap.at))}` : ''}. It'll update when you're back online.`;
      render();
    } else {
      state.phase = isIOS && !isStandalone ? 'install' : 'pair';
      if (!(e instanceof AuthError)) state.error = e.message;
      render();
    }
  }
}

// Coming back online (or back to the app) after a failed start retries automatically.
function retryIfStuck() {
  if (state.phase === 'app') refresh();
  // Not on the pairing or install screens: rebuilding them would wipe a half-typed code.
  else if (!['loading', 'pair', 'install'].includes(state.phase) && state.error && navigator.onLine !== false) boot();
}
window.addEventListener('online', retryIfStuck);

(async function start() {
  await boot();
  hideSplash();
  startPolling();
  if (state.phase === 'app' && state.push.supported) checkPush().catch(() => {});
})();

// Notifications open the Instinct iPhone app when it's installed (the web app is what receives them).
function openNative(path) {
  if (!/^(today|deadlines|ask\/[A-Za-z0-9_-]{1,64})$/.test(path)) return;
  location.href = `instinct-widgets://${path}`;
}
(() => {
  const params = new URLSearchParams(location.search);
  const native = params.get('native');
  if (!native) return;
  params.delete('native');
  history.replaceState(null, '', `${location.pathname}${params.size ? `?${params}` : ''}`);
  openNative(native);
})();
