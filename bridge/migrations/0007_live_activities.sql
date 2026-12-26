-- Live Activities the agent puts on the Lock Screen / Dynamic Island (countdown, timer, progress, status).
-- Times are epoch ms. iOS keeps a Live Activity for about 8 hours, so end_at is never later than that.
CREATE TABLE live_activities (
  id TEXT PRIMARY KEY,
  key TEXT,                                -- optional agent-chosen key: posting it again updates the running one
  title TEXT NOT NULL,
  subtitle TEXT,
  style TEXT NOT NULL,                     -- countdown | timer | progress | status
  target_at INTEGER,                       -- countdown end
  started_at INTEGER,                      -- timer counts up from here
  progress REAL,                           -- 0..1
  status TEXT,
  note TEXT,
  symbol TEXT,                             -- SF Symbol name
  color TEXT,                              -- named system colour or #RRGGBB
  url TEXT,
  state TEXT NOT NULL DEFAULT 'active',    -- active | ended | dismissed (the user removed it)
  end_at INTEGER,                          -- ends by itself at this time
  dismiss_in_minutes INTEGER NOT NULL DEFAULT 0,  -- how long the final state stays on screen after it ends
  shown_at INTEGER,                        -- first time the phone put it on screen
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  ended_at INTEGER
);
CREATE UNIQUE INDEX live_activities_key_active ON live_activities (key) WHERE key IS NOT NULL AND state = 'active';
CREATE INDEX live_activities_state ON live_activities (state, updated_at);
