-- Paired phones. Only a SHA-256 hash of each device token is stored.
CREATE TABLE devices (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  token_hash TEXT NOT NULL UNIQUE,
  apns_token TEXT,
  created_at INTEGER NOT NULL,
  last_seen_at INTEGER,
  revoked_at INTEGER
);

-- One-time pairing codes, hashed, short-lived.
CREATE TABLE pairing_codes (
  code_hash TEXT PRIMARY KEY,
  expires_at INTEGER NOT NULL,
  used_at INTEGER
);

-- Live updates pushed by the agent ("things you need to know").
CREATE TABLE updates (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  body TEXT,
  priority TEXT NOT NULL,
  url TEXT,
  created_at INTEGER NOT NULL,
  expires_at INTEGER,
  read_at INTEGER
);
CREATE INDEX updates_created_at ON updates (created_at DESC);

-- To-dos with deadlines, created by either the agent or you.
CREATE TABLE todos (
  id TEXT PRIMARY KEY,
  external_id TEXT UNIQUE,
  title TEXT NOT NULL,
  notes TEXT,
  due_at INTEGER,
  priority TEXT NOT NULL DEFAULT 'normal',
  source TEXT NOT NULL,
  done INTEGER NOT NULL DEFAULT 0,
  completed_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  deleted_at INTEGER
);
CREATE INDEX todos_open_due ON todos (done, due_at);

-- The agent's briefing and schedule for a given day (YYYY-MM-DD).
CREATE TABLE days (
  date TEXT PRIMARY KEY,
  headline TEXT,
  summary TEXT,
  schedule TEXT NOT NULL DEFAULT '[]',
  updated_at INTEGER NOT NULL
);

-- Replay guard for HMAC-signed agent requests.
CREATE TABLE seen_signatures (
  signature TEXT PRIMARY KEY,
  expires_at INTEGER NOT NULL
);
