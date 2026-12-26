-- "Get me home": where you are (only if you choose to share it) and where home is.
ALTER TABLE actions ADD COLUMN pickup_lat REAL;
ALTER TABLE actions ADD COLUMN pickup_lon REAL;
ALTER TABLE actions ADD COLUMN pickup_accuracy_m INTEGER;
ALTER TABLE actions ADD COLUMN destination TEXT;

-- Address -> coordinates lookups (OpenStreetMap Nominatim), cached so each address is looked up once.
CREATE TABLE geocode_cache (
  query_hash TEXT PRIMARY KEY,
  lat REAL,
  lon REAL,
  label TEXT,
  created_at INTEGER NOT NULL
);
