-- Places on the Map tab: ones you saved (Library, Gym…), where you parked, and pins Instinct dropped for you.
CREATE TABLE map_places (
  id TEXT PRIMARY KEY,
  key TEXT,                              -- agent-chosen key: posting it again updates that pin
  source TEXT NOT NULL,                  -- user | agent
  kind TEXT NOT NULL,                    -- place | parking | pin
  label TEXT NOT NULL,
  symbol TEXT,                           -- SF Symbol name
  color TEXT,                            -- named colour or #RRGGBB
  note TEXT,                             -- e.g. "Room 204, east entrance"
  address TEXT,
  lat REAL NOT NULL,
  lon REAL NOT NULL,
  url TEXT,
  expires_at INTEGER,                    -- pins and parking go away by themselves
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX map_places_key ON map_places (key) WHERE key IS NOT NULL;
CREATE INDEX map_places_kind ON map_places (kind, updated_at DESC);
