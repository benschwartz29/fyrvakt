-- Apple Watch pairing (device-authorization flow): the watch shows a short code, an
-- already-paired phone approves it, then the watch collects its own device token once.
CREATE TABLE watch_pairings (
  id TEXT PRIMARY KEY,
  secret_hash TEXT NOT NULL UNIQUE,
  code_hash TEXT NOT NULL UNIQUE,
  device_name TEXT NOT NULL,
  status TEXT NOT NULL,            -- pending | approved | consumed
  approved_by TEXT,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);
