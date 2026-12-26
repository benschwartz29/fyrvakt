// What it's like out there, for choosing how to get somewhere: the weather now and over the next
// few hours (Open-Meteo, free and keyless) and transit trouble: CTA alerts in Chicago, MetroRail delays in Austin.
// Coordinates are rounded to ~1 km before they leave the bridge, and answers are kept for a few
// minutes so opening the map again doesn't ask again.
import { Env, HttpError } from './lib';
import { nearRail, railAlerts } from './transit';

const UA = 'InstinctCompanion/1.0 (personal assistant bridge)';
const WEATHER_TTL = 10 * 60_000;
const ALERTS_TTL = 5 * 60_000;

export interface Weather {
  temp_f: number;
  feels_f: number;
  wind_mph: number;
  /** WMO weather code. */
  code: number;
  summary: string;
  /** The next few hours: temperature and chance of rain, hour by hour. */
  hours: { at: string; temp_f: number; rain_chance: number }[];
  /** The next stretch of rain within 2 hours, if any (15-minute steps). */
  rain: { from: string; to: string; peak_mm: number } | null;
}

export interface TransitAlert {
  id: string;
  headline: string;
  impact: string;
  severity: number;
  major: boolean;
  /** Lines and routes it affects, e.g. "Red Line", "#22 Clark". */
  routes: string[];
  url: string | null;
}

const weatherCache = new Map<string, { at: number; value: Weather }>();
let alertsCache: { at: number; value: TransitAlert[] } | null = null;

function describe(code: number): string {
  if (code === 0) return 'Clear';
  if (code <= 2) return 'Partly cloudy';
  if (code === 3) return 'Cloudy';
  if (code === 45 || code === 48) return 'Fog';
  if (code >= 51 && code <= 57) return 'Drizzle';
  if (code >= 61 && code <= 67) return 'Rain';
  if (code >= 71 && code <= 77) return 'Snow';
  if (code >= 80 && code <= 82) return 'Showers';
  if (code === 85 || code === 86) return 'Snow showers';
  if (code >= 95) return 'Thunderstorms';
  return 'Mixed';
}

/** Local wall-clock time from Open-Meteo ("2026-10-22T15:15") → ISO 8601 with the city's offset. */
function withOffset(local: string, offsetSeconds: number): string {
  const sign = offsetSeconds < 0 ? '-' : '+';
  const abs = Math.abs(offsetSeconds);
  const hh = String(Math.floor(abs / 3600)).padStart(2, '0'), mm = String(Math.floor((abs % 3600) / 60)).padStart(2, '0');
  return `${local}:00${sign}${hh}:${mm}`;
}

export async function weather(env: Env, lat: number, lon: number): Promise<Weather | null> {
  const key = `${lat.toFixed(2)},${lon.toFixed(2)}`;
  const hit = weatherCache.get(key);
  if (hit && Date.now() - hit.at < WEATHER_TTL) return hit.value;
  const url = new URL(env.OPEN_METEO_URL || 'https://api.open-meteo.com/v1/forecast');
  url.searchParams.set('latitude', lat.toFixed(2));
  url.searchParams.set('longitude', lon.toFixed(2));
  url.searchParams.set('current', 'temperature_2m,apparent_temperature,weather_code,wind_speed_10m');
  url.searchParams.set('minutely_15', 'precipitation');
  url.searchParams.set('hourly', 'temperature_2m,precipitation_probability');
  url.searchParams.set('forecast_hours', '6');
  url.searchParams.set('forecast_minutely_15', '8');
  url.searchParams.set('temperature_unit', 'fahrenheit');
  url.searchParams.set('wind_speed_unit', 'mph');
  url.searchParams.set('timezone', env.TIMEZONE || 'America/Chicago');
  let res: Response;
  try {
    // A slow forecast mustn't hold up the map: give up after a few seconds.
    res = await fetch(url.toString(), { headers: { 'user-agent': UA, accept: 'application/json' }, signal: AbortSignal.timeout(6000) });
  } catch {
    return null;
  }
  if (!res.ok) return null;
  type OM = {
    utc_offset_seconds: number;
    current: { temperature_2m: number; apparent_temperature: number; weather_code: number; wind_speed_10m: number };
    hourly?: { time: string[]; temperature_2m: number[]; precipitation_probability: (number | null)[] };
    minutely_15?: { time: string[]; precipitation: (number | null)[] };
  };
  let d: OM;
  try {
    d = (await res.json()) as OM;
  } catch {
    return null;
  }
  if (!d.current) return null;
  const off = d.utc_offset_seconds ?? 0;
  const m = d.minutely_15;
  let rain: Weather['rain'] = null;
  if (m?.time?.length) {
    // Each 15-minute value is the rain that fell in the 15 minutes *before* its time.
    const Q = 15 * 60_000;
    const wet = m.time.map((t, i) => ({ end: Date.parse(withOffset(t, off)), mm: m.precipitation[i] ?? 0 }))
      .filter((x) => x.mm >= 0.1 && x.end > Date.now());
    if (wet.length) {
      const from = Math.max(wet[0].end - Q, Date.now() - Q);
      // The first stretch only: rain, a break, then more rain later is "rain until the break".
      let to = wet[0].end;
      for (const x of wet.slice(1)) {
        if (x.end - to > Q) break;
        to = x.end;
      }
      rain = { from: new Date(from).toISOString(), to: new Date(to).toISOString(), peak_mm: Math.max(...wet.map((x) => x.mm)) };
    }
  }
  const h = d.hourly;
  const value: Weather = {
    temp_f: Math.round(d.current.temperature_2m),
    feels_f: Math.round(d.current.apparent_temperature),
    wind_mph: Math.round(d.current.wind_speed_10m),
    code: d.current.weather_code,
    summary: describe(d.current.weather_code),
    hours: h?.time ? h.time.slice(0, 6).map((t, i) => ({ at: withOffset(t, off), temp_f: Math.round(h.temperature_2m[i]), rain_chance: h.precipitation_probability[i] ?? 0 })) : [],
    rain,
  };
  weatherCache.set(key, { at: Date.now(), value });
  if (weatherCache.size > 200) weatherCache.delete(weatherCache.keys().next().value!);
  return value;
}

/** Train-line alerts and any major alert, worst first (bus stop moves and the like are left out). */
export async function transitAlerts(env: Env): Promise<TransitAlert[]> {
  if (alertsCache && Date.now() - alertsCache.at < ALERTS_TTL) return alertsCache.value;
  const url = new URL(env.CTA_ALERTS_URL || 'https://www.transitchicago.com/api/1.0/alerts.aspx');
  url.searchParams.set('outputType', 'JSON');
  url.searchParams.set('activeonly', 'true');
  let res: Response;
  try {
    res = await fetch(url.toString(), { headers: { 'user-agent': UA, accept: 'application/json' }, signal: AbortSignal.timeout(6000) });
  } catch {
    return alertsCache?.value ?? [];
  }
  if (!res.ok) return alertsCache?.value ?? [];
  type Svc = { ServiceType?: string; ServiceName?: string; ServiceId?: string };
  type A = {
    AlertId: string; Headline?: string; Impact?: string; SeverityScore?: string; MajorAlert?: string;
    AlertURL?: { '#cdata-section'?: string }; ImpactedService?: { Service?: Svc | Svc[] };
  };
  let list: A[] = [];
  try {
    const d = (await res.json()) as { CTAAlerts?: { Alert?: A | A[] } };
    const a = d.CTAAlerts?.Alert;
    list = Array.isArray(a) ? a : a ? [a] : [];
  } catch {
    return alertsCache?.value ?? [];
  }
  const value = list
    .map((a): TransitAlert & { rail: boolean } => {
      const svc = a.ImpactedService?.Service;
      const services = Array.isArray(svc) ? svc : svc ? [svc] : [];
      const routes = services.map((s) => (s.ServiceType === 'B' ? `#${s.ServiceId} ${s.ServiceName ?? ''}`.trim() : s.ServiceName ?? '')).filter(Boolean);
      const link = a.AlertURL?.['#cdata-section'] ?? null;
      return {
        id: String(a.AlertId),
        headline: (a.Headline ?? 'Service alert').slice(0, 120),
        impact: (a.Impact ?? '').slice(0, 80),
        severity: Number(a.SeverityScore ?? 0) || 0,
        major: a.MajorAlert === '1',
        routes: routes.slice(0, 6),
        url: link ? link.replace(/^http:/, 'https:') : null,
        rail: services.some((s) => s.ServiceType === 'R' || s.ServiceType === 'T'),
      };
    })
    // Train trouble that changes a trip, and any major alert. Not "Normal Service" or restored-service
    // notices, and not elevator notes unless they're serious.
    .filter((a) => !/normal service|restored|resumed|back to normal/i.test(`${a.impact} ${a.headline}`))
    .filter((a) => a.major || (a.rail && /delay|reroute|suspend|shuttle|no trains|not stopping|bypass|single.track|significant|planned work|closed|closure/i.test(`${a.impact} ${a.headline}`)))
    .filter((a) => !/elevator/i.test(a.impact) || a.severity >= 20)
    // Trouble that changes a trip first (delays, reroutes), then major notices, then the rest.
    .sort((a, b) => {
      const trouble = (x: TransitAlert) => Number(/delay|reroute|suspend|shuttle|no trains|not stopping|bypass|single.track/i.test(`${x.impact} ${x.headline}`));
      return trouble(b) - trouble(a) || Number(b.major) - Number(a.major) || b.severity - a.severity;
    })
    .slice(0, 6)
    .map(({ id, headline, impact, severity, major, routes, url }) => ({ id, headline, impact, severity, major, routes, url }));
  alertsCache = { at: Date.now(), value };
  return value;
}

export async function conditions(env: Env, lat: number, lon: number) {
  if (Math.abs(lat) > 90 || Math.abs(lon) > 180) throw new HttpError(400, 'lat and lon are out of range');
  // Alerts come from the agency where the person is: Austin's Red Line (from live trip data), Chicago's CTA, or none
  // (a Chicago train delay means nothing in Austin).
  const chicago = Math.abs(lat - 41.88) < 0.9 && Math.abs(lon + 87.63) < 1.2;
  const [w, alerts] = await Promise.all([weather(env, lat, lon), nearRail(lat, lon) ? railAlerts(env) : chicago ? transitAlerts(env) : Promise.resolve([])]);
  return { weather: w, transit_alerts: alerts };
}
