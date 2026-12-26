-- Travel times the phone worked out with Apple Maps for today's legs, so the agent's leave-by times are real.
CREATE TABLE travel_legs (
  date TEXT NOT NULL,                    -- YYYY-MM-DD (America/Chicago)
  from_key TEXT NOT NULL,                -- "you", "home" or an event key (title|start ISO)
  to_key TEXT NOT NULL,
  from_label TEXT NOT NULL,
  to_label TEXT NOT NULL,
  mode TEXT NOT NULL,                    -- walk | transit | scooter | drive
  travel_s INTEGER NOT NULL,
  distance_m INTEGER,
  depart_after INTEGER,                  -- epoch ms: the earliest you can set off
  arrive_by INTEGER,                     -- epoch ms: when the next thing starts (null for the trip home)
  leave_at INTEGER,                      -- epoch ms: when to set off to arrive a few minutes early
  spare_s INTEGER,                       -- time to spare (negative: you'd be late)
  real INTEGER NOT NULL DEFAULT 0,       -- 1 when Apple Maps answered, 0 for an estimate
  late_notified INTEGER NOT NULL DEFAULT 0,
  computed_at INTEGER NOT NULL,
  PRIMARY KEY (date, from_key, to_key)
);

-- Other names a saved place goes by, e.g. "LSC" for every room in that building.
ALTER TABLE map_places ADD COLUMN aliases TEXT;  -- JSON array of lowercase strings
