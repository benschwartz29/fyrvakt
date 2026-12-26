-- Makerspace: the agent's own projects. Each has versions (a self-contained page) and a build journal; you can react.
CREATE TABLE makerspace_projects (
  id TEXT PRIMARY KEY,
  key TEXT UNIQUE,
  title TEXT NOT NULL,
  tagline TEXT,
  description TEXT,
  symbol TEXT,
  color TEXT,
  status TEXT NOT NULL DEFAULT 'building',  -- idea | building | shipped | paused | archived
  version INTEGER NOT NULL DEFAULT 0,       -- latest version number (0 = nothing to run yet)
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE makerspace_versions (
  project_id TEXT NOT NULL,
  version INTEGER NOT NULL,
  html TEXT NOT NULL,
  notes TEXT,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (project_id, version)
);
CREATE TABLE makerspace_journal (
  id TEXT PRIMARY KEY,
  project_id TEXT NOT NULL,
  kind TEXT NOT NULL,                       -- note | milestone | idea | question
  text TEXT NOT NULL,
  created_at INTEGER NOT NULL
);
CREATE INDEX makerspace_journal_project ON makerspace_journal (project_id, created_at DESC);
CREATE TABLE makerspace_feedback (
  id TEXT PRIMARY KEY,
  project_id TEXT NOT NULL,
  kind TEXT NOT NULL,                       -- love | keep_going | note
  text TEXT,
  created_at INTEGER NOT NULL,
  seen_at INTEGER
);
