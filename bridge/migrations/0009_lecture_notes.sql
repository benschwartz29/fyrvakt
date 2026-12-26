-- Notes from lectures and meetings, sent by the Note Taker app. The agent can list, search and read them.
-- Times are epoch ms.
CREATE TABLE lecture_notes (
  id TEXT PRIMARY KEY,                   -- the recording's id in Note Taker (stable, so re-syncs update in place)
  title TEXT NOT NULL,
  style TEXT NOT NULL DEFAULT 'general', -- lecture | meeting | general
  recorded_at INTEGER NOT NULL,
  duration_sec INTEGER NOT NULL DEFAULT 0,
  summary TEXT,                          -- short excerpt for lists, taken from the notes
  notes TEXT NOT NULL,                   -- Markdown
  transcript TEXT,                       -- optional, timestamped paragraphs
  device_id TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  deleted_at INTEGER
);
CREATE INDEX lecture_notes_recorded ON lecture_notes (deleted_at, recorded_at DESC);
