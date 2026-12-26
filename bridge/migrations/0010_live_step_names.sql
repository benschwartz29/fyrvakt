-- A "steps" Live Activity can name its stages (JSON array of strings, 2-8 of them).
ALTER TABLE live_activities ADD COLUMN step_names TEXT;
