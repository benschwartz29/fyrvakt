-- Which class a recording belongs to (Note Taker sorts notes into the user's classes).
ALTER TABLE lecture_notes ADD COLUMN course TEXT;
CREATE INDEX lecture_notes_course ON lecture_notes (course, recorded_at DESC);
