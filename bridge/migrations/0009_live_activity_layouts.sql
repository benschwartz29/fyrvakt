-- More ways to lay out a Live Activity (hero, journey, steps, ring, stats), plus saved presets.
ALTER TABLE live_activities ADD COLUMN layout TEXT;       -- standard | hero | journey | steps | ring | stats (null = standard)
ALTER TABLE live_activities ADD COLUMN preset TEXT;       -- the preset it started from, if any
ALTER TABLE live_activities ADD COLUMN value_text TEXT;   -- replaces the big value, e.g. "6 of 8" or "Gate B7"
ALTER TABLE live_activities ADD COLUMN from_label TEXT;   -- journey: where it starts
ALTER TABLE live_activities ADD COLUMN to_label TEXT;     -- journey: where it ends
ALTER TABLE live_activities ADD COLUMN step INTEGER;      -- steps: the current step (1-based)
ALTER TABLE live_activities ADD COLUMN steps INTEGER;     -- steps: how many there are
ALTER TABLE live_activities ADD COLUMN metrics TEXT;      -- JSON: up to 3 {label, value}
ALTER TABLE live_activities ADD COLUMN source TEXT NOT NULL DEFAULT 'agent';  -- agent | user (made in the app)

-- Presets saved by the agent or by the user. The built-in ones live in the code.
CREATE TABLE live_presets (
  name TEXT PRIMARY KEY,
  label TEXT NOT NULL,
  description TEXT,
  fields TEXT NOT NULL,                   -- JSON of the default fields
  source TEXT NOT NULL,                   -- agent | user
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
