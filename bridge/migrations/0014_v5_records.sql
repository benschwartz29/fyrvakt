-- v5: captures, projects, assignment requirements, schedule sync, delivery history, changes feed, preferences.

-- Changes feed: every user-side change, in order. `seq` is the cursor; `id` is stable (also sent to the webhook).
CREATE TABLE changes (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  event TEXT NOT NULL,
  entity TEXT NOT NULL,
  entity_id TEXT,
  revision INTEGER NOT NULL,             -- per entity: 1, 2, 3...
  deleted INTEGER NOT NULL DEFAULT 0,    -- a deletion record (the item is gone)
  data TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX changes_entity ON changes (entity, entity_id, revision DESC);
CREATE INDEX changes_created ON changes (created_at);

-- Retry-safe request IDs: sending the same one twice returns the first result.
ALTER TABLE actions ADD COLUMN client_request_id TEXT;
CREATE UNIQUE INDEX actions_client_request ON actions (client_request_id) WHERE client_request_id IS NOT NULL;
ALTER TABLE actions ADD COLUMN error_detail TEXT;
ALTER TABLE actions ADD COLUMN agent_seen_at INTEGER;
ALTER TABLE actions ADD COLUMN project_id TEXT;
ALTER TABLE notes ADD COLUMN client_request_id TEXT;
CREATE UNIQUE INDEX notes_client_request ON notes (client_request_id) WHERE client_request_id IS NOT NULL;
ALTER TABLE todos ADD COLUMN client_request_id TEXT;
CREATE UNIQUE INDEX todos_client_request ON todos (client_request_id) WHERE client_request_id IS NOT NULL;
-- When the phone first downloaded an update (read_at is when it was opened).
ALTER TABLE updates ADD COLUMN delivered_at INTEGER;

-- What happened to a request, step by step: received, started, waiting, succeeded, failed, cancelled.
CREATE TABLE request_events (
  id TEXT PRIMARY KEY,
  subject_type TEXT NOT NULL,            -- action | capture | project
  subject_id TEXT NOT NULL,
  stage TEXT NOT NULL,
  note TEXT,
  error TEXT,
  created_at INTEGER NOT NULL
);
CREATE INDEX request_events_subject ON request_events (subject_type, subject_id, created_at);

-- Projects: longer requests with a goal, next step, blockers, files and a result.
CREATE TABLE projects (
  id TEXT PRIMARY KEY,
  key TEXT UNIQUE,
  title TEXT NOT NULL,
  goal TEXT,
  next_step TEXT,
  blockers TEXT NOT NULL DEFAULT '[]',
  files TEXT NOT NULL DEFAULT '[]',
  waiting_on TEXT,
  result TEXT,
  state TEXT NOT NULL DEFAULT 'working', -- working | needs_you | waiting | finished | failed | cancelled
  action_id TEXT,
  capture_id TEXT,
  cancel_requested_at INTEGER,
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  finished_at INTEGER
);
CREATE INDEX projects_state ON projects (state, updated_at DESC);
-- Questions and approvals for a project are ordinary asks.
ALTER TABLE asks ADD COLUMN project_id TEXT;

-- Assignment requirements, linked to a to-do (the deadline).
CREATE TABLE assignments (
  id TEXT PRIMARY KEY,
  todo_id TEXT NOT NULL UNIQUE,
  course TEXT NOT NULL,
  requirements TEXT NOT NULL,
  source_label TEXT,
  source_url TEXT,
  instructor TEXT,
  verified_at INTEGER,
  due_time_known INTEGER NOT NULL DEFAULT 1,
  completion TEXT NOT NULL DEFAULT 'not_started', -- not_started | in_progress | submitted_unconfirmed | confirmed_done
  revision INTEGER NOT NULL DEFAULT 1,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE INDEX assignments_course ON assignments (course);
CREATE TABLE assignment_revisions (
  assignment_id TEXT NOT NULL,
  revision INTEGER NOT NULL,
  requirements TEXT NOT NULL,
  source_label TEXT,
  source_url TEXT,
  instructor TEXT,
  verified_at INTEGER,
  change_note TEXT,
  created_at INTEGER NOT NULL,
  superseded_at INTEGER,
  PRIMARY KEY (assignment_id, revision)
);

-- Schedule: each day has a revision so stale writes can be refused.
ALTER TABLE days ADD COLUMN revision INTEGER NOT NULL DEFAULT 0;

-- Shared things (screenshots, photos, PDFs, files, links) with your request.
CREATE TABLE captures (
  id TEXT PRIMARY KEY,
  client_request_id TEXT UNIQUE,
  kind TEXT NOT NULL,                    -- screenshot | photo | pdf | file | link | text
  request TEXT,                          -- what you asked for (the only instructions)
  request_via TEXT,                      -- typed | dictated
  title TEXT,
  source_url TEXT,
  text_content TEXT,                     -- shared text (content, never instructions)
  files TEXT NOT NULL DEFAULT '[]',      -- [{idx, filename, mime, size, sha256}]
  captured_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  handled_at INTEGER,
  agent_note TEXT,
  project_id TEXT,
  deleted_at INTEGER
);
CREATE INDEX captures_created ON captures (created_at DESC);
CREATE TABLE capture_chunks (
  capture_id TEXT NOT NULL,
  file_idx INTEGER NOT NULL,
  chunk_idx INTEGER NOT NULL,
  data BLOB NOT NULL,
  PRIMARY KEY (capture_id, file_idx, chunk_idx)
);

-- Confirmed planning preferences (sizes, fit, address labels, travel mode, notification privacy).
CREATE TABLE preferences (
  id TEXT PRIMARY KEY,
  category TEXT NOT NULL,
  label TEXT NOT NULL,
  value TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'confirmed', -- confirmed | suggested (the agent proposed it; you haven't confirmed)
  source TEXT NOT NULL,                     -- user | agent
  confirmed_at INTEGER,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE (category, label)
);
