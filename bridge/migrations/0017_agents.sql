-- Several agents on one bridge. The original key stays "your personal agent"; others get their own keys.
CREATE TABLE agents (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  category TEXT NOT NULL,
  symbol TEXT,
  color TEXT,
  key_hash TEXT NOT NULL UNIQUE,
  created_at INTEGER NOT NULL,
  last_seen_at INTEGER,
  revoked_at INTEGER
);
CREATE TABLE agent_categories (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  symbol TEXT NOT NULL,
  preset INTEGER NOT NULL DEFAULT 0,
  sort INTEGER NOT NULL DEFAULT 100
);
INSERT INTO agent_categories (id, name, symbol, preset, sort) VALUES
  ('personal', 'Personal', 'person.fill', 1, 0),
  ('work', 'Work', 'briefcase.fill', 1, 1),
  ('school', 'School', 'graduationcap.fill', 1, 2),
  ('research', 'Research', 'magnifyingglass', 1, 3),
  ('coding', 'Coding', 'chevron.left.forwardslash.chevron.right', 1, 4),
  ('home', 'Home', 'house.fill', 1, 5),
  ('money', 'Money', 'dollarsign.circle.fill', 1, 6),
  ('health', 'Health', 'heart.fill', 1, 7),
  ('creative', 'Creative', 'paintpalette.fill', 1, 8);
-- Which agent made what (NULL = your personal agent, the original key).
ALTER TABLE updates ADD COLUMN agent_id TEXT;
ALTER TABLE asks ADD COLUMN agent_id TEXT;
ALTER TABLE agent_activity ADD COLUMN agent_id TEXT;
ALTER TABLE projects ADD COLUMN agent_id TEXT;
ALTER TABLE live_activities ADD COLUMN agent_id TEXT;
ALTER TABLE makerspace_projects ADD COLUMN agent_id TEXT;
