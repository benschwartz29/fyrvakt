-- Snooze: hide a to-do (and hold its reminders) until a time, then nudge once.
ALTER TABLE todos ADD COLUMN snoozed_until INTEGER;
ALTER TABLE todos ADD COLUMN snooze_notified_at INTEGER;

-- Update feed cleanup: swipe-to-dismiss.
ALTER TABLE updates ADD COLUMN dismissed_at INTEGER;

-- Quick-capture notes the agent can read.
CREATE TABLE notes (
  id TEXT PRIMARY KEY,
  text TEXT NOT NULL,
  due_at INTEGER,
  created_at INTEGER NOT NULL,
  handled_at INTEGER,
  deleted_at INTEGER
);
CREATE INDEX notes_created ON notes (created_at DESC);

-- One-tap requests from the phone to the agent (e.g. "Get me home").
CREATE TABLE actions (
  id TEXT PRIMARY KEY,
  type TEXT NOT NULL,
  status TEXT NOT NULL,
  note TEXT,
  device_id TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX actions_recent ON actions (created_at DESC);

-- What the agent is doing right now (latest row) plus recent activity.
CREATE TABLE agent_activity (
  id TEXT PRIMARY KEY,
  state TEXT NOT NULL,
  label TEXT NOT NULL,
  detail TEXT,
  updated_at INTEGER NOT NULL
);
CREATE INDEX agent_activity_recent ON agent_activity (updated_at DESC);
