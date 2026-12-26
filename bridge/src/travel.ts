// Travel times for today's legs, worked out on the phone with Apple Maps (real walking, transit and
// driving times, which the bridge can't get for free) and sent here so the agent can use them:
// leave_by = start − travel_s − a few minutes, and a heads-up when a leg can't be made.
import { Body, Env, HttpError, iso, isoDate, oneOf, time } from './lib';

const MODES = ['walk', 'transit', 'scooter', 'drive'] as const;
const DAY = 86_400_000;

interface Row {
  date: string;
  from_key: string;
  to_key: string;
  from_label: string;
  to_label: string;
  mode: string;
  travel_s: number;
  distance_m: number | null;
  depart_after: number | null;
  arrive_by: number | null;
  leave_at: number | null;
  spare_s: number | null;
  real: number;
  late_notified: number;
  computed_at: number;
}

const out = (r: Row) => ({
  date: r.date,
  from: { key: r.from_key, label: r.from_label },
  to: { key: r.to_key, label: r.to_label },
  mode: r.mode,
  travel_s: r.travel_s,
  travel_min: Math.round(r.travel_s / 60),
  distance_m: r.distance_m,
  depart_after: iso(r.depart_after),
  arrive_by: iso(r.arrive_by),
  leave_at: iso(r.leave_at),
  spare_s: r.spare_s,
  /** True when the time came from Apple Maps; false for a straight-line estimate. */
  real: r.real === 1,
  computed_at: iso(r.computed_at),
});
export type TravelLeg = ReturnType<typeof out>;

/** A number, clamped into range: one odd leg (a very long trip, a big negative spare) mustn't sink the whole day. */
function int(v: unknown, field: string, min: number, max: number): number | null {
  if (v === undefined || v === null) return null;
  if (typeof v !== 'number' || !Number.isFinite(v)) throw new HttpError(400, `${field} must be a number`);
  return Math.round(Math.min(max, Math.max(min, v)));
}

/** Text cut to length (labels and keys are for display and matching, so a long title is shortened, not refused). */
function clip(v: unknown, max: number): string | null {
  if (typeof v !== 'string') return null;
  const t = v.replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069]+/g, ' ').replace(/\s+/g, ' ').trim();
  return t ? t.slice(0, max) : null;
}

/**
 * Replaces the legs for a day (the phone sends all of them each time it recomputes).
 * Returns the legs that just turned late, so the caller can tell the agent once.
 */
export async function putTravelLegs(env: Env, b: Body): Promise<{ legs: TravelLeg[]; newlyLate: TravelLeg[] }> {
  const date = isoDate(b.date, 'date');
  if (!date) throw new HttpError(400, 'date is required (YYYY-MM-DD)');
  if (!Array.isArray(b.legs) || b.legs.length > 12) throw new HttpError(400, 'legs must be an array of up to 12 legs');
  const tz = env.TIMEZONE || 'America/Chicago';
  const now = Date.now();
  const rows = (b.legs as Body[]).map((l, i) => {
    if (typeof l !== 'object' || l === null) throw new HttpError(400, `legs[${i}] must be an object`);
    const from = (l.from ?? {}) as Body, to = (l.to ?? {}) as Body;
    const fromKey = clip(from.key, 200), toKey = clip(to.key, 200);
    if (!fromKey || !toKey) throw new HttpError(400, `legs[${i}] needs from.key and to.key`);
    const travel = int(l.travel_s, `legs[${i}].travel_s`, 0, 6 * 3600);
    if (travel === null) throw new HttpError(400, `legs[${i}].travel_s is required`);
    return {
      fromKey, toKey,
      fromLabel: clip(from.label, 120) ?? fromKey,
      toLabel: clip(to.label, 120) ?? toKey,
      mode: oneOf(l.mode, `legs[${i}].mode`, MODES, 'walk'),
      travel,
      distance: int(l.distance_m, `legs[${i}].distance_m`, 0, 500_000),
      departAfter: time(l.depart_after, `legs[${i}].depart_after`, tz),
      arriveBy: time(l.arrive_by, `legs[${i}].arrive_by`, tz),
      leaveAt: time(l.leave_at, `legs[${i}].leave_at`, tz),
      spare: int(l.spare_s, `legs[${i}].spare_s`, -12 * 3600, 24 * 3600),
      real: l.real === true ? 1 : 0,
    };
  });
  // What the agent was already told about, by the event you'd be late to (where you set off from can
  // change as you move, and that isn't news), so a re-send doesn't repeat it.
  const { results: before } = await env.DB.prepare('SELECT to_key FROM travel_legs WHERE date = ? AND late_notified = 1').bind(date)
    .all<{ to_key: string }>();
  const told = new Set(before.map((r) => r.to_key));
  const newlyLate = rows.filter((r, i) =>
    r.spare !== null && r.spare < 0 && r.arriveBy !== null && r.arriveBy > now && !told.has(r.toKey) &&
    rows.findIndex((x) => x.toKey === r.toKey) === i);
  const late = new Set(newlyLate.map((r) => r.toKey));
  await env.DB.batch([
    env.DB.prepare('DELETE FROM travel_legs WHERE date = ?').bind(date),
    ...rows.map((r) =>
      env.DB.prepare(
        `INSERT INTO travel_legs (date, from_key, to_key, from_label, to_label, mode, travel_s, distance_m, depart_after, arrive_by, leave_at, spare_s, real, late_notified, computed_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT (date, from_key, to_key) DO NOTHING`,
      ).bind(date, r.fromKey, r.toKey, r.fromLabel, r.toLabel, r.mode, r.travel, r.distance, r.departAfter, r.arriveBy, r.leaveAt, r.spare, r.real,
        told.has(r.toKey) || late.has(r.toKey) ? 1 : 0, now),
    ),
  ]);
  const legs = await listTravelLegs(env, date);
  return { legs, newlyLate: legs.filter((l) => late.has(l.to.key)) };
}

export async function listTravelLegs(env: Env, date: string): Promise<TravelLeg[]> {
  const { results } = await env.DB.prepare('SELECT * FROM travel_legs WHERE date = ? ORDER BY COALESCE(arrive_by, 9e15), depart_after').bind(date).all<Row>();
  return results.map(out);
}

export function pruneTravelLegs(env: Env, now: number) {
  return [env.DB.prepare('DELETE FROM travel_legs WHERE computed_at < ?').bind(now - 3 * DAY)];
}
