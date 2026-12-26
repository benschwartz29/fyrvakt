// Free map data from OpenStreetMap: nearby places (Overpass API) and address lookup (Nominatim).
// The phone asks the bridge, and the bridge asks OpenStreetMap, so OpenStreetMap never sees
// your phone's IP. Coordinates are rounded (~100 m for nearby, ~1 km for address lookups) before
// leaving the bridge. Looked-up addresses are cached for up to 30 days; your live position is never stored.
import { sha256Hex } from './crypto';
import { Env, HttpError } from './lib';

const UA = 'InstinctCompanion/1.0 (personal assistant bridge; https://github.com/)';

export const PLACE_CATEGORIES: Record<string, { label: string; filters: string[] }> = {
  coffee: { label: 'Coffee', filters: ['["amenity"="cafe"]'] },
  food: { label: 'Food', filters: ['["amenity"~"^(restaurant|fast_food|food_court)$"]'] },
  study: { label: 'Study spots', filters: ['["amenity"~"^(library|coworking_space)$"]', '["amenity"="cafe"]["internet_access"~"wlan|yes"]'] },
  groceries: { label: 'Groceries', filters: ['["shop"~"^(supermarket|convenience|greengrocer)$"]'] },
  pharmacy: { label: 'Pharmacy', filters: ['["amenity"="pharmacy"]', '["healthcare"="pharmacy"]'] },
  transit: { label: 'Transit', filters: ['["highway"="bus_stop"]', '["railway"~"^(station|halt|tram_stop)$"]', '["public_transport"="station"]'] },
  atm: { label: 'ATM', filters: ['["amenity"="atm"]', '["amenity"="bank"]["atm"="yes"]'] },
  gas: { label: 'Gas', filters: ['["amenity"="fuel"]'] },
  gym: { label: 'Gym', filters: ['["leisure"="fitness_centre"]'] },
  parking: { label: 'Parking', filters: ['["amenity"="parking"]["access"!="private"]'] },
};

export function coord(v: string | null, field: string, min: number, max: number): number {
  const n = Number(v);
  if (v === null || v === '' || !Number.isFinite(n) || n < min || n > max) throw new HttpError(400, `${field} must be a number between ${min} and ${max}`);
  return n;
}

const round = (n: number, places: number) => Math.round(n * 10 ** places) / 10 ** places;

export function distanceM(aLat: number, aLon: number, bLat: number, bLon: number): number {
  const R = 6371e3, rad = Math.PI / 180;
  const dLat = (bLat - aLat) * rad, dLon = (bLon - aLon) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(aLat * rad) * Math.cos(bLat * rad) * Math.sin(dLon / 2) ** 2;
  return Math.round(2 * R * Math.asin(Math.sqrt(h)));
}

export interface Place {
  id: string;
  name: string;
  category: string;
  lat: number;
  lon: number;
  distance_m: number;
  address: string | null;
  opening_hours: string | null;
  website: string | null;
}

interface OverpassElement {
  type: string;
  id: number;
  lat?: number;
  lon?: number;
  center?: { lat: number; lon: number };
  tags?: Record<string, string>;
}

function addressOf(t: Record<string, string>): string | null {
  const street = [t['addr:housenumber'], t['addr:street']].filter(Boolean).join(' ');
  return [street, t['addr:city']].filter(Boolean).join(', ') || null;
}

function safeWebsite(v: string | undefined): string | null {
  if (!v) return null;
  try {
    const u = new URL(v.startsWith('http') ? v : `https://${v}`);
    return u.protocol === 'https:' || u.protocol === 'http:' ? u.toString() : null;
  } catch {
    return null;
  }
}

/** Nearby places from OpenStreetMap, nearest first. Results are cached for 10 minutes per area. */
export async function nearby(env: Env, lat: number, lon: number, category: string, radiusM: number): Promise<Place[]> {
  // Own keys only: 'constructor' or '__proto__' must not pass as a category.
  const cat = Object.prototype.hasOwnProperty.call(PLACE_CATEGORIES, category) ? PLACE_CATEGORIES[category] : undefined;
  if (!cat) throw new HttpError(400, `category must be one of: ${Object.keys(PLACE_CATEGORIES).join(', ')}`);
  // ~110 m grid: enough for "what's near me", without sending an exact position anywhere.
  const qLat = round(lat, 3), qLon = round(lon, 3);
  const body = `[out:json][timeout:15];(${cat.filters.map((f) => `nwr${f}["name"](around:${radiusM},${qLat},${qLon});`).join('')});out center tags 60;`;
  // The free public servers get overloaded, so try a few, each with a short time limit.
  const endpoints = env.OVERPASS_URL
    ? [env.OVERPASS_URL]
    : ['https://overpass-api.de/api/interpreter', 'https://overpass.private.coffee/api/interpreter', 'https://overpass.kumi.systems/api/interpreter'];

  const cache = typeof caches !== 'undefined' ? (caches as unknown as { default: Cache }).default : null;
  const freshKey = new Request(`https://cache.instinct/nearby/${category}/${qLat}/${qLon}/${radiusM}`);
  const staleKey = new Request(`https://cache.instinct/nearby-stale/${category}/${qLat}/${qLon}/${radiusM}`);
  let data: { elements?: OverpassElement[] } | null = null;
  const hit = await cache?.match(freshKey).catch(() => undefined);
  if (hit) data = await hit.json();
  if (!data) {
    let lastStatus = 0;
    for (const endpoint of endpoints) {
      try {
        const res = await fetch(endpoint, {
          method: 'POST',
          headers: { 'content-type': 'application/x-www-form-urlencoded', 'user-agent': UA, accept: 'application/json' },
          body: `data=${encodeURIComponent(body)}`,
          signal: AbortSignal.timeout(10000),
        });
        if (!res.ok) {
          lastStatus = res.status;
          continue;
        }
        const json = (await res.json()) as { elements?: OverpassElement[] };
        if (!Array.isArray(json.elements)) continue;
        data = json;
        break;
      } catch {
        // timeout or network error: try the next server
      }
    }
    if (data) {
      const stored = JSON.stringify(data);
      await Promise.all([
        cache?.put(freshKey, new Response(stored, { headers: { 'cache-control': 'max-age=1800' } })),
        cache?.put(staleKey, new Response(stored, { headers: { 'cache-control': 'max-age=604800' } })),
      ]).catch(() => {});
    } else {
      // Every server is busy: fall back to the last results for this spot, if any.
      const stale = await cache?.match(staleKey).catch(() => undefined);
      if (stale) data = await stale.json();
      else throw new HttpError(503, lastStatus === 429 ? 'The map service is busy. Try again in a minute.' : "The free map service isn't responding right now. Try again in a minute.");
    }
  }

  const seen = new Set<string>();
  const places: Place[] = [];
  for (const el of data?.elements ?? []) {
    const pLat = el.lat ?? el.center?.lat, pLon = el.lon ?? el.center?.lon;
    const t = el.tags ?? {};
    if (pLat === undefined || pLon === undefined || !t.name) continue;
    const key = `${t.name.toLowerCase()}|${round(pLat, 3)}|${round(pLon, 3)}`;
    if (seen.has(key)) continue; // same place mapped as a node and a building
    seen.add(key);
    places.push({
      id: `${el.type}/${el.id}`,
      name: t.name.slice(0, 120),
      category,
      lat: pLat,
      lon: pLon,
      distance_m: distanceM(lat, lon, pLat, pLon),
      address: addressOf(t),
      opening_hours: t.opening_hours?.slice(0, 200) ?? null,
      website: safeWebsite(t.website ?? t['contact:website']),
    });
  }
  return places.sort((a, b) => a.distance_m - b.distance_m).slice(0, 30);
}

export interface Geocoded {
  lat: number;
  lon: number;
  label: string;
}

/** Address/place name -> coordinates, cached forever per query (Nominatim asks for caching). */
export async function geocode(env: Env, query: string, near?: { lat: number; lon: number }): Promise<Geocoded | null> {
  const q = query.trim().replace(/\s+/g, ' ').slice(0, 200);
  if (!q) return null;
  const nearKey = near ? `${round(near.lat, 2)},${round(near.lon, 2)}` : '';
  const hash = await sha256Hex(`${q.toLowerCase()}|${nearKey}`);
  const cached = await env.DB.prepare('SELECT lat, lon, label, created_at FROM geocode_cache WHERE query_hash = ?').bind(hash)
    .first<{ lat: number | null; lon: number | null; label: string | null; created_at: number }>();
  // "Not found" is only remembered for a day (the place may be added to the map later).
  if (cached && (cached.lat !== null || Date.now() - cached.created_at < 86_400_000)) {
    return cached.lat === null ? null : { lat: cached.lat, lon: cached.lon!, label: cached.label ?? q };
  }

  const url = new URL(env.NOMINATIM_URL || 'https://nominatim.openstreetmap.org/search');
  url.searchParams.set('format', 'jsonv2');
  url.searchParams.set('limit', '1');
  url.searchParams.set('q', q);
  if (near) {
    near = { lat: round(near.lat, 2), lon: round(near.lon, 2) };
    // Prefer results within ~50 km of you, without excluding others.
    // Only accept results within ~50 km of you: short names like "Cafe on 5th" exist all over the world.
    const d = 0.5;
    url.searchParams.set('viewbox', `${near.lon - d},${near.lat + d},${near.lon + d},${near.lat - d}`);
    url.searchParams.set('bounded', '1');
  }
  let res: Response;
  try {
    res = await fetch(url.toString(), { headers: { 'user-agent': UA, accept: 'application/json', 'accept-language': 'en' } });
  } catch {
    throw new HttpError(502, "Couldn't reach the map service. Try again in a moment.");
  }
  if (res.status === 429) throw new HttpError(503, 'The map service is busy. Try again in a minute.');
  if (!res.ok) throw new HttpError(502, `Map service error (${res.status})`);
  const list = (await res.json()) as { lat: string; lon: string; display_name: string; name?: string }[];
  const hit = list[0];
  const result = hit ? { lat: Number(hit.lat), lon: Number(hit.lon), label: (hit.name || hit.display_name).slice(0, 200) } : null;
  await env.DB.prepare('INSERT OR REPLACE INTO geocode_cache (query_hash, lat, lon, label, created_at) VALUES (?, ?, ?, ?, ?)')
    .bind(hash, result?.lat ?? null, result?.lon ?? null, result?.label ?? null, Date.now())
    .run();
  return result;
}
