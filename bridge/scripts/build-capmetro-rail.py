#!/usr/bin/env python3
"""Builds src/data/capmetro-rail.json (the MetroRail Red Line timetable) from Capital Metro's GTFS schedule zip.

  curl -L -o /tmp/capmetro-gtfs.zip 'https://data.texas.gov/download/r4v4-vz24/application%2Fx-zip-compressed'
  python3 scripts/build-capmetro-rail.py /tmp/capmetro-gtfs.zip

The zip is ~33 MB (too big to read on every request), so only the rail route is kept. Re-run when the feed's
`valid_until` date nears (CapMetro publishes a new schedule every few months).
"""
import csv, io, json, sys, zipfile, collections

ROUTE = '550'
zf = zipfile.ZipFile(sys.argv[1])
def rows(name):
    with zf.open(name) as f:
        yield from csv.DictReader(io.TextIOWrapper(f, encoding='utf-8-sig'))

trips = {r['trip_id']: r for r in rows('trips.txt') if r['route_id'] == ROUTE}
times = collections.defaultdict(list)
for r in rows('stop_times.txt'):
    if r['trip_id'] in trips:
        h, m, s = map(int, r['departure_time'].split(':'))
        times[r['trip_id']].append((int(r['stop_sequence']), r['stop_id'], h * 3600 + m * 60 + s))
stops_all = {r['stop_id']: r for r in rows('stops.txt')}
# Station order from the longest southbound-to-northbound run (Downtown first, Leander last), then flipped so the
# list reads north to south like the line map.
longest = max((v for tid, v in times.items() if trips[tid]['trip_headsign'].endswith('Leander Station NB')), key=len)
station_ids = [sid for _, sid, _ in sorted(longest)][::-1]
assert set(station_ids) == {sid for v in times.values() for _, sid, _ in v}, 'a station is missing from the longest trip'
index = {sid: i for i, sid in enumerate(station_ids)}
services = {t['service_id'] for t in trips.values()}
dates = collections.defaultdict(list)
for r in rows('calendar_dates.txt'):
    if r['service_id'] in services and r['exception_type'] == '1':
        d = r['date']
        dates[f'{d[:4]}-{d[4:6]}-{d[6:]}'].append(r['service_id'])
feed = next(rows('feed_info.txt'))
out = {
    'source': 'Capital Metro GTFS',
    'valid_from': f"{feed['feed_start_date'][:4]}-{feed['feed_start_date'][4:6]}-{feed['feed_start_date'][6:]}",
    'valid_until': f"{feed['feed_end_date'][:4]}-{feed['feed_end_date'][4:6]}-{feed['feed_end_date'][6:]}",
    'route': {'id': ROUTE, 'name': 'MetroRail Red Line', 'color': '#E2231A'},
    # North to south, the way the line is drawn.
    'stations': [{'id': sid, 'name': stops_all[sid]['stop_name'].replace(' Station', ''), 'lat': round(float(stops_all[sid]['stop_lat']), 6),
                  'lon': round(float(stops_all[sid]['stop_lon']), 6)} for sid in station_ids],
    # service id -> dates it runs
    'days': dict(sorted(dates.items())),
    # [trip_id, service_id, direction (0 = north, toward Leander; 1 = south, toward Downtown), headsign, [[station index, seconds after midnight], ...]]
    'trips': [[tid, t['service_id'], (1 if t['trip_headsign'].endswith('SB') else 0), t['trip_headsign'].replace('550 ', '').replace(' Station', '').replace(' NB', '').replace(' SB', ''),
               [[index[sid], secs] for _, sid, secs in sorted(times[tid])]] for tid, t in sorted(trips.items())],
}
json.dump(out, open('src/data/capmetro-rail.json', 'w'), separators=(',', ':'))
print(len(out['trips']), 'trips,', len(out['stations']), 'stations,', len(out['days']), 'days')
