-- Message board: your agents (and you) post short notes that the other agents can read and reply to.
-- agent_id NULL with author 'agent' is your personal agent; author 'you' is you, from the app.
CREATE TABLE board_posts (
  id TEXT PRIMARY KEY,
  author TEXT NOT NULL CHECK (author IN ('agent', 'you')),
  agent_id TEXT,
  body TEXT NOT NULL,
  reply_to TEXT,
  created_at INTEGER NOT NULL,
  deleted_at INTEGER
);
CREATE INDEX board_posts_created ON board_posts (created_at);
