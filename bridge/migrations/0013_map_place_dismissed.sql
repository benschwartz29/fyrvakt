-- A pin from the agent that the user removed is remembered (by its key), so the agent's next
-- update with the same key doesn't put it back.
ALTER TABLE map_places ADD COLUMN dismissed_at INTEGER;
