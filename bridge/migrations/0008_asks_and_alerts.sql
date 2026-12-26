-- Things the agent needs from you: a question, a yes/no approval, or a draft to send or edit.
-- Times are epoch ms.
CREATE TABLE asks (
  id TEXT PRIMARY KEY,
  key TEXT,                              -- optional agent-chosen key: posting it again updates the pending one
  kind TEXT NOT NULL,                    -- question | approval | draft
  title TEXT NOT NULL,
  body TEXT,
  options TEXT,                          -- JSON array of button labels (question / approval)
  draft_channel TEXT,                    -- email | message (draft)
  draft_to TEXT,
  draft_subject TEXT,
  draft_body TEXT,
  url TEXT,
  priority TEXT NOT NULL DEFAULT 'normal',
  state TEXT NOT NULL DEFAULT 'pending', -- pending | answered | cancelled | expired
  answer TEXT,                           -- the button you tapped (draft: send | revise | discard)
  answer_text TEXT,                      -- a typed reply, or what to change in a draft
  edited_subject TEXT,                   -- draft as you sent it, when you edited it
  edited_body TEXT,
  snoozed_until INTEGER,                 -- "Later": hidden until then
  expires_at INTEGER,
  answered_at INTEGER,
  handled_at INTEGER,                    -- the agent acted on your answer
  agent_note TEXT,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX asks_key_pending ON asks (key) WHERE key IS NOT NULL AND state = 'pending';
CREATE INDEX asks_state ON asks (state, created_at DESC);

-- "Tell me when": something you asked the agent to watch for ("ping me when Klavan replies").
CREATE TABLE alerts (
  id TEXT PRIMARY KEY,
  text TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'active',  -- active | fired | cancelled
  agent_note TEXT,                       -- e.g. "Watching your inbox"
  fired_title TEXT,
  fired_body TEXT,
  fired_at INTEGER,
  fire_count INTEGER NOT NULL DEFAULT 0,
  expires_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX alerts_state ON alerts (state, created_at DESC);
