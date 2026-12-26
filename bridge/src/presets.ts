import { Body, Env, HttpError, iso, plain } from './lib';

// ---- Live Activity presets: ready-made starting points the agent (or the user) can use as they are or remix -----

export const LIVE_LAYOUTS = ['standard', 'hero', 'journey', 'steps', 'ring', 'stats'] as const;
export type LiveLayout = (typeof LIVE_LAYOUTS)[number];

export const LAYOUT_HELP: Record<LiveLayout, string> = {
  standard: 'Icon, title and one value on the right (a bar underneath for progress). The all-rounder.',
  hero: 'One big centred number or word: a countdown, timer or status. Best for focus sessions, cooking, meetings.',
  journey: 'from → to with a moving dot along a line, and the time left on the right. Needs progress or target_at. For rides, deliveries, flights.',
  steps: 'A row of segments with the current step filled in and its name below. Needs steps (2–8) and step.',
  ring: 'A circular gauge with the value inside, title and subtitle beside it. Needs progress. For downloads, goals, counts.',
  stats: 'A title with up to 3 small label/value tiles (and the timer or progress if you give one). Needs metrics. For workouts and study sessions.',
};

export interface LivePreset {
  name: string;
  label: string;
  description: string;
  source: 'builtin' | 'agent' | 'user';
  /** Defaults: any field you send yourself replaces them. */
  fields: Body;
  /** What you still have to send. */
  needs: string[];
  example: Body;
}

const builtin = (p: Omit<LivePreset, 'source'>): LivePreset => ({ ...p, source: 'builtin' });

export const BUILTIN_PRESETS: LivePreset[] = [
  builtin({
    name: 'timer', label: 'Timer', description: 'A stopwatch counting up from now.',
    fields: { layout: 'hero', style: 'timer', symbol: 'stopwatch.fill', subtitle: 'Elapsed' },
    needs: ['title'], example: { preset: 'timer', title: 'Reading' },
  }),
  builtin({
    name: 'countdown', label: 'Countdown', description: 'Counts down to a moment.',
    fields: { layout: 'hero', style: 'countdown', symbol: 'hourglass', duration_minutes: 10 },
    needs: ['title', 'target_at or duration_minutes'], example: { preset: 'countdown', title: 'Laundry done', duration_minutes: 40 },
  }),
  builtin({
    name: 'focus', label: 'Focus session', description: 'A calm countdown for deep work.',
    fields: { layout: 'hero', style: 'countdown', symbol: 'brain.head.profile', color: 'indigo', subtitle: 'Focus', duration_minutes: 25, dismiss_in_minutes: 5, status: 'Done' },
    needs: ['title'], example: { preset: 'focus', title: 'Econ problem set', duration_minutes: 50 },
  }),
  builtin({
    name: 'meeting', label: 'Meeting', description: 'Time until a meeting or class starts.',
    fields: { layout: 'hero', style: 'countdown', symbol: 'person.2.fill', color: 'blue', status: 'Starting' },
    needs: ['title', 'target_at or duration_minutes'], example: { preset: 'meeting', title: 'Office hours', subtitle: 'Room 204', duration_minutes: 20 },
  }),
  builtin({
    name: 'cooking', label: 'Cooking', description: 'Kitchen timer with a plain hero number.',
    fields: { layout: 'hero', style: 'countdown', symbol: 'fork.knife', color: 'orange', status: 'Ready', duration_minutes: 15, dismiss_in_minutes: 10 },
    needs: ['title'], example: { preset: 'cooking', title: 'Pasta', duration_minutes: 11 },
  }),
  builtin({
    name: 'delivery', label: 'Delivery', description: 'An order moving from the shop to you.',
    fields: { layout: 'journey', style: 'progress', symbol: 'shippingbox.fill', color: 'orange', from_label: 'Shop', to_label: 'You', status: 'On the way', progress: 0.1 },
    needs: ['title', 'progress (update it as it moves)'], example: { preset: 'delivery', title: 'Chipotle order', key: 'order:4821', progress: 0.4, status: 'Driver nearby' },
  }),
  builtin({
    name: 'ride', label: 'Ride', description: 'A car on its way, counting down to arrival.',
    fields: { layout: 'journey', style: 'countdown', symbol: 'car.fill', color: 'green', from_label: 'Pickup', to_label: 'Drop-off', status: 'Arrived' },
    needs: ['title', 'target_at or duration_minutes (arrival)'], example: { preset: 'ride', title: 'Uber to campus', duration_minutes: 9, subtitle: 'Grey Camry' },
  }),
  builtin({
    name: 'flight', label: 'Flight', description: 'Departure to arrival, with the gate or status.',
    fields: { layout: 'journey', style: 'countdown', symbol: 'airplane', color: 'blue', from_label: 'AUS', to_label: 'ORD', status: 'Landed' },
    needs: ['title', 'target_at (arrival)', 'started_at is optional'], example: { preset: 'flight', title: 'UA 1234', from_label: 'AUS', to_label: 'ORD', target_at: '2026-10-21T18:30:00-05:00' },
  }),
  builtin({
    name: 'steps', label: 'Steps', description: 'A job in a few stages, with the current stage named.',
    fields: { layout: 'steps', style: 'status', symbol: 'list.bullet.clipboard', steps: 4, step: 1 },
    needs: ['title', 'step', 'status (the current stage name)'], example: { preset: 'steps', title: 'Moving out', steps: 5, step: 2, status: 'Packing the kitchen' },
  }),
  builtin({
    name: 'progress', label: 'Progress', description: 'A ring that fills as something finishes.',
    fields: { layout: 'ring', style: 'progress', symbol: 'arrow.triangle.2.circlepath', color: 'teal', progress: 0 },
    needs: ['title', 'progress'], example: { preset: 'progress', title: 'Backing up photos', progress: 0.35 },
  }),
  builtin({
    name: 'goal', label: 'Daily goal', description: 'A ring toward a count, like glasses of water.',
    fields: { layout: 'ring', style: 'progress', symbol: 'target', color: 'green', progress: 0 },
    needs: ['title', 'progress', 'value_text (e.g. "6 of 8")'], example: { preset: 'goal', title: 'Water', progress: 0.75, value_text: '6 of 8' },
  }),
  builtin({
    name: 'workout', label: 'Workout', description: 'A running clock with live numbers.',
    fields: { layout: 'stats', style: 'timer', symbol: 'figure.run', color: 'red' },
    needs: ['title', 'metrics (up to 3)'], example: { preset: 'workout', title: 'Morning run', metrics: [{ label: 'Distance', value: '2.4 mi' }, { label: 'Pace', value: '8:10' }, { label: 'Heart', value: '152' }] },
  }),
  builtin({
    name: 'study', label: 'Study session', description: 'A running clock with a few study numbers.',
    fields: { layout: 'stats', style: 'timer', symbol: 'book.fill', color: 'purple' },
    needs: ['title', 'metrics (up to 3)'], example: { preset: 'study', title: 'Econ review', metrics: [{ label: 'Chapter', value: '7' }, { label: 'Cards', value: '34' }] },
  }),
  builtin({
    name: 'alert', label: 'Heads up', description: 'A short urgent message.',
    fields: { layout: 'standard', style: 'status', symbol: 'exclamationmark.triangle.fill', color: 'orange' },
    needs: ['title', 'status'], example: { preset: 'alert', title: 'Class moved', status: 'Room 310' },
  }),
  builtin({
    name: 'status', label: 'Status', description: 'A plain card with a word or two on the right.',
    fields: { layout: 'standard', style: 'status', symbol: 'sparkles' },
    needs: ['title', 'status'], example: { preset: 'status', title: 'Checking Populi', status: 'Working' },
  }),
];

const BUILTIN_NAMES = new Set(BUILTIN_PRESETS.map((p) => p.name));
export const PRESET_NAME = /^[a-z][a-z0-9_-]{1,31}$/;
const MAX_SAVED = 30;

interface PresetRow {
  name: string;
  label: string;
  description: string | null;
  fields: string;
  source: 'agent' | 'user';
  created_at: number;
  updated_at: number;
}

const savedOut = (r: PresetRow): LivePreset & { created_at: string | null; updated_at: string | null } => ({
  name: r.name,
  label: r.label,
  description: r.description ?? '',
  source: r.source,
  fields: JSON.parse(r.fields) as Body,
  needs: ['title'],
  example: { preset: r.name, title: r.label },
  created_at: iso(r.created_at),
  updated_at: iso(r.updated_at),
});

/** Built-in presets first, then the saved ones (newest first). */
export async function listPresets(env: Env): Promise<LivePreset[]> {
  const { results } = await env.DB.prepare('SELECT * FROM live_presets ORDER BY updated_at DESC').all<PresetRow>();
  return [...BUILTIN_PRESETS, ...results.map(savedOut)];
}

export async function findPreset(env: Env, name: string): Promise<LivePreset | null> {
  const b = BUILTIN_PRESETS.find((p) => p.name === name);
  if (b) return b;
  const row = await env.DB.prepare('SELECT * FROM live_presets WHERE name = ?').bind(name).first<PresetRow>();
  return row ? savedOut(row) : null;
}

/** `fields` must already be validated by the caller (see cleanPresetFields in data.ts). */
export async function savePreset(env: Env, source: 'agent' | 'user', name: string, label: unknown, description: unknown, fields: Body): Promise<LivePreset> {
  if (!PRESET_NAME.test(name)) throw new HttpError(400, 'name must be 2–32 lowercase letters, digits, - or _, starting with a letter');
  if (BUILTIN_NAMES.has(name)) throw new HttpError(409, `"${name}" is a built-in preset. Pick another name.`);
  const existing = await env.DB.prepare('SELECT source FROM live_presets WHERE name = ?').bind(name).first<{ source: string }>();
  // The user can change anything (and then owns it); the agent can't overwrite what the user built.
  if (existing && source === 'agent' && existing.source === 'user') throw new HttpError(409, `The user saved a preset called "${name}". Pick another name.`);
  if (!existing) {
    const { n } = (await env.DB.prepare('SELECT COUNT(*) AS n FROM live_presets').first<{ n: number }>())!;
    if (n >= MAX_SAVED) throw new HttpError(409, `You can save up to ${MAX_SAVED} presets. Delete one first.`);
  }
  const now = Date.now();
  await env.DB.prepare(
    `INSERT INTO live_presets (name, label, description, fields, source, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)
     ON CONFLICT (name) DO UPDATE SET label = excluded.label, description = excluded.description, fields = excluded.fields, source = excluded.source, updated_at = excluded.updated_at`,
  )
    .bind(name, plain(label, 'label', 40) ?? name, plain(description, 'description', 140), JSON.stringify(fields), source, now, now)
    .run();
  return (await findPreset(env, name))!;
}

export async function deletePreset(env: Env, source: 'agent' | 'user', name: string): Promise<void> {
  if (BUILTIN_NAMES.has(name)) throw new HttpError(400, 'Built-in presets can’t be deleted');
  const row = await env.DB.prepare('SELECT source FROM live_presets WHERE name = ?').bind(name).first<{ source: string }>();
  if (!row) throw new HttpError(404, 'Preset not found');
  // The user can remove any preset; the agent only its own.
  if (source === 'agent' && row.source === 'user') throw new HttpError(403, 'This preset was saved by the user');
  await env.DB.prepare('DELETE FROM live_presets WHERE name = ?').bind(name).run();
}
