-- Web Push subscriptions (Home Screen web app). Payloads are end-to-end encrypted to these keys.
CREATE TABLE push_subscriptions (
  id TEXT PRIMARY KEY,
  device_id TEXT NOT NULL REFERENCES devices (id),
  endpoint TEXT NOT NULL UNIQUE,
  p256dh TEXT NOT NULL,
  auth TEXT NOT NULL,
  created_at INTEGER NOT NULL
);

-- Small key/value store for app settings (e.g. reminder lead time).
CREATE TABLE settings (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

-- Server-side deadline reminders: remember which ones were already sent.
ALTER TABLE todos ADD COLUMN early_reminded_at INTEGER;
ALTER TABLE todos ADD COLUMN due_reminded_at INTEGER;
CREATE INDEX todos_reminders ON todos (done, deleted_at, due_at);
