// Austin MetroRail (Capital Metro's Red Line): every scheduled train from the published timetable, plus how late
// or early each one is running from Capital Metro's open GTFS-realtime feed (keyless, protobuf).
// The timetable is a small JSON file built from the agency's schedule zip (scripts/build-capmetro-rail.py), so a
// request never has to read the 33 MB zip. It's valid until the feed's end date and needs a rebuild after that.
import timetable from './data/capmetro-rail.json';
import { Env, HttpError } from './lib';

const UA = 'InstinctCompanion/1.0 (personal assistant bridge)';
const DEFAULT_TRIP_UPDATES = 'https://data.texas.gov/download/rmk2-acnw/application%2Foctet-stream';
const LIVE_TTL = 20_000;
const ROUTE_ID = timetable.route.id;

type Trip = [string, string, number, string, [number, number][]];
const TRIPS = timetable.trips as Trip[];

export interface Station { id: string; slug: string; name: string; lat: number; lon: number }
const slug = (name: string) => name.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
export const stations: Station[] = timetable.stations.map((s) => ({ ...s, slug: slug(s.name) }));

/** A station by id ("5534"), slug ("plaza-saltillo") or name ("Plaza Saltillo"). */
function findStation(key: string | undefined): number {
  const k = (key ?? '').trim().toLowerCase();
  const i = stations.findIndex((s) => s.id === k || s.slug === slug(k));
  if (i < 0) throw new HttpError(404, 'Unknown station. Use an id or slug from /v1/transit/rail.');
  return i;
}

export interface Departure {
  trip_id: string;
  /** Where the train is heading. */
  headsign: string;
  /** "north" (toward Leander) or "south" (toward Downtown). */
  direction: 'north' | 'south';
  /** The timetable time, ISO 8601 with the city's offset. */
  scheduled: string;
  /** The expected time: the timetable time plus the live delay when there is one. */
  expected: string;
  /** Seconds late (negative = early). Null when there's no live report for this train. */
  delay_s: number | null;
  /** True when the time comes from a live report. */
  live: boolean;
  minutes_away: number;
}

/** Midnight of a local date as a UTC instant, with DST handled (Texas is America/Chicago like the rest of the bridge). */
function localMidnight(date: string, tz: string): number {
  const [y, m, d] = date.split('-').map(Number);
  const guess = Date.UTC(y, m - 1, d);
  // Whatever offset the zone has at that moment, taken from what it prints for a UTC guess.
  const part = (t: number) => {
    const f = new Intl.DateTimeFormat('en-US', { timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' })
      .formatToParts(new Date(t)).reduce<Record<string, number>>((o, p) => (p.type !== 'literal' ? { ...o, [p.type]: Number(p.value) } : o), {});
    return Date.UTC(f.year, f.month - 1, f.day, f.hour, f.minute, f.second) - t;
  };
  let t = guess - part(guess);
  t = guess - part(t);
  return t;
}

function localDate(ms: number, tz: string): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: tz }).format(new Date(ms));
}

function isoWithOffset(ms: number, tz: string): string {
  const f = new Intl.DateTimeFormat('en-CA', { timeZone: tz, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit' })
    .formatToParts(new Date(ms)).reduce<Record<string, string>>((o, p) => (p.type !== 'literal' ? { ...o, [p.type]: p.value } : o), {});
  const asUtc = Date.UTC(+f.year, +f.month - 1, +f.day, +f.hour, +f.minute, +f.second);
  const off = Math.round((asUtc - Math.floor(ms / 1000) * 1000) / 60_000);
  const sign = off < 0 ? '-' : '+';
  const hh = String(Math.floor(Math.abs(off) / 60)).padStart(2, '0'), mm = String(Math.abs(off) % 60).padStart(2, '0');
  return `${f.year}-${f.month}-${f.day}T${f.hour}:${f.minute}:${f.second}${sign}${hh}:${mm}`;
}

// MARK: live feed

/** Reads just the fields we need from a GTFS-realtime FeedMessage (protobuf), without a library. */
function readVarint(b: Uint8Array, at: { i: number }): number {
  let r = 0, mul = 1;
  for (;;) {
    const x = b[at.i++];
    if (x === undefined) throw new Error('truncated');
    r += (x & 0x7f) * mul;
    if (x < 0x80) return r;
    mul *= 128;
  }
}

function* fields(b: Uint8Array): Generator<[number, number, number | Uint8Array]> {
  const at = { i: 0 };
  while (at.i < b.length) {
    const key = readVarint(b, at);
    const field = Math.floor(key / 8), wire = key % 8;
    if (wire === 0) yield [field, 0, readVarint(b, at)];
    else if (wire === 2) {
      const len = readVarint(b, at);
      yield [field, 2, b.subarray(at.i, at.i + len)];
      at.i += len;
    } else if (wire === 1) at.i += 8;
    else if (wire === 5) at.i += 4;
    else throw new Error('bad wire type');
  }
}

const text = (b: Uint8Array) => new TextDecoder().decode(b);
/** Protobuf int32 fields hold negatives as huge unsigned numbers. */
const signed32 = (n: number) => (n > 0x7fffffff ? n - 2 ** 32 : n);

interface LiveStop { station: string; delay: number | null; time: number | null }
export interface LiveTrip { tripId: string; delay: number | null; canceled: boolean; stops: LiveStop[] }

/** Trip updates for the rail route: per train, the delay at stops it hasn't reached yet. */
export function parseTripUpdates(buf: Uint8Array): LiveTrip[] {
  const out: LiveTrip[] = [];
  for (const [f, w, v] of fields(buf)) {
    if (f !== 2 || w !== 2) continue; // FeedMessage.entity
    for (const [f2, w2, v2] of fields(v as Uint8Array)) {
      if (f2 !== 3 || w2 !== 2) continue; // FeedEntity.trip_update
      let tripId = '', route = '', canceled = false, delay: number | null = null;
      const stops: LiveStop[] = [];
      for (const [f3, w3, v3] of fields(v2 as Uint8Array)) {
        if (f3 === 1 && w3 === 2) { // TripDescriptor
          for (const [f4, w4, v4] of fields(v3 as Uint8Array)) {
            if (f4 === 1 && w4 === 2) tripId = text(v4 as Uint8Array);
            else if (f4 === 5 && w4 === 2) route = text(v4 as Uint8Array);
            else if (f4 === 4 && w4 === 0 && v4 === 3) canceled = true; // schedule_relationship CANCELED
          }
        } else if (f3 === 5 && w3 === 0) delay = signed32(v3 as number);
        else if (f3 === 2 && w3 === 2) { // StopTimeUpdate
          const s: LiveStop = { station: '', delay: null, time: null };
          for (const [f4, w4, v4] of fields(v3 as Uint8Array)) {
            if (f4 === 4 && w4 === 2) s.station = text(v4 as Uint8Array);
            else if ((f4 === 2 || f4 === 3) && w4 === 2) { // arrival / departure
              for (const [f5, w5, v5] of fields(v4 as Uint8Array)) {
                if (f5 === 1 && w5 === 0) s.delay = signed32(v5 as number);
                else if (f5 === 2 && w5 === 0) s.time = v5 as number;
              }
            }
          }
          stops.push(s);
        }
      }
      if (route === ROUTE_ID || TRIPS.some((t) => t[0] === tripId)) out.push({ tripId, delay, canceled, stops });
    }
  }
  return out;
}

let live: { at: number; value: Map<string, LiveTrip> } | null = null;

async function liveTrips(env: Env): Promise<Map<string, LiveTrip> | null> {
  if (live && Date.now() - live.at < LIVE_TTL) return live.value;
  try {
    const res = await fetch(env.CAPMETRO_TRIP_UPDATES_URL || DEFAULT_TRIP_UPDATES, { headers: { 'user-agent': UA }, signal: AbortSignal.timeout(9000) });
    if (!res.ok) { console.warn(`capmetro trip updates: HTTP ${res.status}`); return live?.value ?? null; }
    const value = new Map(parseTripUpdates(new Uint8Array(await res.arrayBuffer())).map((t) => [t.tripId, t]));
    live = { at: Date.now(), value };
    return value;
  } catch (e) {
    console.warn(`capmetro trip updates failed: ${e}`);
    // A slow or broken feed shouldn't take the timetable down with it: fall back to the last good answer, or none.
    return live && Date.now() - live.at < 5 * 60_000 ? live.value : null;
  }
}

// MARK: queries

/** Trips that run on a local date (the timetable lists which service ids run on which days). */
function tripsOn(date: string): Trip[] {
  const services = new Set((timetable.days as Record<string, string[]>)[date] ?? []);
  return TRIPS.filter((t) => services.has(t[1]));
}

export function meta() {
  return {
    route: timetable.route,
    stations,
    valid_from: timetable.valid_from,
    valid_until: timetable.valid_until,
  };
}

export interface BoardOptions { stationId?: string; direction?: 'north' | 'south'; limit?: number; at?: number }

/** The next trains from a station, soonest first, with live delays where Capital Metro reports them. */
export async function departures(env: Env, o: BoardOptions): Promise<{ station: Station; departures: Departure[]; live_feed: boolean; covered: boolean }> {
  const tz = env.TIMEZONE || 'America/Chicago';
  const now = o.at ?? Date.now();
  const idx = findStation(o.stationId);
  const station = stations[idx];
  const feed = await liveTrips(env);
  // Trains run past midnight (times above 24:00 belong to the day before), so look at yesterday's service too.
  const day = localDate(now, tz);
  const yesterday = localDate(now - 86_400_000, tz);
  const base = (d: string) => localMidnight(d, tz);
  const covered = Boolean((timetable.days as Record<string, string[]>)[day]);
  const list: Departure[] = [];
  for (const d of [yesterday, day]) {
    for (const t of tripsOn(d)) {
      const stop = t[4].find((s) => s[0] === idx);
      if (!stop) continue;
      const dir = t[2] === 0 ? 'north' : 'south';
      if (o.direction && o.direction !== dir) continue;
      // The last stop of the run is arrival only: nobody boards there.
      if (t[4][t[4].length - 1][0] === idx) continue;
      const scheduled = base(d) + stop[1] * 1000;
      const lt = feed?.get(t[0]);
      if (lt?.canceled) continue;
      const here = lt?.stops.find((s) => s.station === station.id);
      // A stop-level report beats the trip's overall delay.
      const delay = here?.delay ?? (here?.time ? Math.round(here.time - scheduled / 1000) : null) ?? lt?.delay ?? null;
      const expected = scheduled + (delay ?? 0) * 1000;
      if (expected < now - 60_000) continue;
      list.push({
        trip_id: t[0], headsign: t[3], direction: dir,
        scheduled: isoWithOffset(scheduled, tz), expected: isoWithOffset(expected, tz),
        delay_s: delay, live: delay !== null, minutes_away: Math.max(0, Math.round((expected - now) / 60_000)),
      });
    }
  }
  list.sort((a, b) => Date.parse(a.expected) - Date.parse(b.expected));
  return { station, departures: list.slice(0, Math.min(Math.max(o.limit ?? 6, 1), 30)), live_feed: feed !== null, covered };
}

/** The full day's timetable for one station and direction: every scheduled train. */
export function daySchedule(env: Env, stationId: string, date: string, direction?: 'north' | 'south') {
  const tz = env.TIMEZONE || 'America/Chicago';
  const idx = findStation(stationId);
  const trains = tripsOn(date).flatMap((t) => {
    const stop = t[4].find((s) => s[0] === idx);
    const dir = t[2] === 0 ? 'north' : 'south';
    if (!stop || (direction && direction !== dir) || t[4][t[4].length - 1][0] === idx) return [];
    return [{ headsign: t[3], direction: dir, time: isoWithOffset(localMidnight(date, tz) + stop[1] * 1000, tz), secs: stop[1] }];
  }).sort((a, b) => a.secs - b.secs).map(({ secs: _s, ...rest }) => rest);
  return { station: stations[idx], date, in_timetable: Boolean((timetable.days as Record<string, string[]>)[date]), trains };
}

// MARK: service alerts (from the live feed)

export interface RailAlert {
  id: string; headline: string; impact: string; severity: number; major: boolean; routes: string[]; url: string | null;
}

/** Distance in km, near enough for "is this person in Austin". */
function km(aLat: number, aLon: number, bLat: number, bLon: number): number {
  const r = Math.PI / 180, x = (bLon - aLon) * r * Math.cos(((aLat + bLat) / 2) * r), y = (bLat - aLat) * r;
  return Math.hypot(x, y) * 6371;
}

/** True when a spot is close enough to the line that its trains are worth mentioning (80 km covers Leander to Austin). */
export function nearRail(lat: number, lon: number): boolean {
  return stations.some((s) => km(lat, lon, s.lat, s.lon) < 80);
}

/** Trouble on the Red Line right now: cancelled trains and trains running well behind, from the live feed. */
export async function railAlerts(env: Env): Promise<RailAlert[]> {
  const feed = await liveTrips(env);
  if (!feed) return [];
  const tz = env.TIMEZONE || 'America/Chicago';
  const now = Date.now();
  const bases = [localDate(now - 86_400_000, tz), localDate(now, tz)].map((d) => ({ d, base: localMidnight(d, tz) }));
  let canceled = 0, worst = 0, late = 0;
  for (const lt of feed.values()) {
    const t = TRIPS.find((x) => x[0] === lt.tripId);
    if (!t) continue;
    if (lt.canceled) { canceled++; continue; }
    // How far behind its next stop is: the report's own delay, or its predicted time against the timetable.
    const upcoming = lt.stops.find((s) => (s.time ?? 0) * 1000 > now - 60_000) ?? lt.stops[0];
    let delay = upcoming?.delay ?? lt.delay;
    if (delay == null && upcoming?.time) {
      const idx = stations.findIndex((s) => s.id === upcoming.station);
      const sched = t[4].find((s) => s[0] === idx)?.[1];
      if (sched !== undefined) {
        // Whichever service day puts the timetable time closest to the prediction.
        const best = bases.map((b) => b.base / 1000 + sched).sort((a, b) => Math.abs(a - upcoming.time!) - Math.abs(b - upcoming.time!))[0];
        delay = upcoming.time - best;
      }
    }
    if (delay != null && delay >= 600) { late++; worst = Math.max(worst, delay); }
  }
  const out: RailAlert[] = [];
  const line = timetable.route.name;
  if (canceled) out.push({ id: 'rail-canceled', headline: `${line}: ${canceled} train${canceled === 1 ? '' : 's'} canceled`, impact: 'Cancellations', severity: 40, major: canceled >= 3, routes: [line], url: null });
  if (late) out.push({ id: 'rail-late', headline: `${line}: ${late === 1 ? 'a train is' : `${late} trains are`} running ${Math.round(worst / 60)} min late`, impact: 'Delays', severity: 30, major: late >= 3, routes: [line], url: null });
  return out;
}
