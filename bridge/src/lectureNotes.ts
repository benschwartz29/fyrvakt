import { Body, Env, HttpError, iso, oneOf, plain, requiredStr, str, time } from './lib';

// ---- Lecture & meeting notes (from the Note Taker app) ------------------------------

export const LECTURE_STYLES = ['lecture', 'meeting', 'general'] as const;
/** Large enough for the notes plus the transcript of a long lecture. */
export const LECTURE_NOTES_MAX_BODY = 1_800_000;
const NOTES_MAX = 100_000;
const TRANSCRIPT_MAX = 400_000;

interface LectureNoteRow {
  id: string;
  deleted_at?: number | null;
  title: string;
  style: string;
  course: string | null;
  recorded_at: number;
  duration_sec: number;
  summary: string | null;
  notes: string;
  transcript: string | null;
  created_at: number;
  updated_at: number;
}

const listOut = (r: LectureNoteRow) => ({
  id: r.id,
  title: r.title,
  style: r.style,
  course: r.course ?? null,
  recorded_at: iso(r.recorded_at),
  duration_minutes: Math.round(r.duration_sec / 60),
  summary: r.summary,
  has_transcript: !!r.transcript,
  updated_at: iso(r.updated_at),
});

const fullOut = (r: LectureNoteRow, withTranscript: boolean) => ({
  ...listOut(r),
  notes: r.notes,
  ...(withTranscript ? { transcript: r.transcript } : {}),
  created_at: iso(r.created_at),
});

/** The Summary section's first paragraph (or the first paragraph at all), as plain text. */
export function summarize(markdown: string): string | null {
  const lines = markdown.split('\n').map((l) => l.trim());
  let start = lines.findIndex((l) => /^#{1,6}\s+summary\b/i.test(l));
  start = start === -1 ? 0 : start + 1;
  const para: string[] = [];
  for (const line of lines.slice(start)) {
    if (!line) {
      if (para.length) break;
      continue;
    }
    if (line.startsWith('#')) {
      if (para.length) break;
      continue;
    }
    para.push(line.replace(/^[-*+]\s+(\[[ xX]\]\s+)?|^\d+[.)]\s+|^>\s?/, ''));
  }
  const text = para.join(' ').replace(/[*_`]/g, '').replace(/\s+/g, ' ').trim();
  if (!text) return null;
  return text.length > 400 ? `${text.slice(0, 399).trimEnd()}…` : text;
}

async function getRow(env: Env, id: string) {
  return env.DB.prepare('SELECT * FROM lecture_notes WHERE id = ? AND deleted_at IS NULL').bind(id).first<LectureNoteRow>();
}

/** Create or replace (same id = the same recording). Returns whether it was new. */
export async function putLectureNote(env: Env, id: string, b: Body, deviceId: string | null) {
  const title = requiredStr(plain(b.title, 'title', 300), 'title', 300);
  const style = oneOf(b.style, 'style', LECTURE_STYLES, 'general');
  const course = plain(b.course, 'course', 100);
  const recordedAt = time(b.recorded_at, 'recorded_at', env.TIMEZONE);
  if (recordedAt === null) throw new HttpError(400, 'recorded_at is required');
  const duration = b.duration_sec ?? 0;
  if (typeof duration !== 'number' || !Number.isFinite(duration) || duration < 0 || duration > 86_400) {
    throw new HttpError(400, 'duration_sec must be a number of seconds between 0 and 86400');
  }
  const notes = requiredStr(b.notes, 'notes', NOTES_MAX);
  const transcript = str(b.transcript, 'transcript', TRANSCRIPT_MAX);

  const now = Date.now();
  const existed = await env.DB.prepare('SELECT deleted_at FROM lecture_notes WHERE id = ?').bind(id).first<{ deleted_at: number | null }>();
  // Only the phone writes these, so sending one it had deleted brings it back.
  await env.DB.prepare(
    `INSERT INTO lecture_notes (id, title, style, course, recorded_at, duration_sec, summary, notes, transcript, device_id, created_at, updated_at, deleted_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL)
     ON CONFLICT(id) DO UPDATE SET title = excluded.title, style = excluded.style, course = excluded.course, recorded_at = excluded.recorded_at,
       duration_sec = excluded.duration_sec, summary = excluded.summary, notes = excluded.notes, transcript = excluded.transcript,
       device_id = excluded.device_id, updated_at = excluded.updated_at, deleted_at = NULL`,
  )
    .bind(id, title, style, course, recordedAt, Math.round(duration), summarize(notes), notes, transcript, deviceId, now, now)
    .run();
  const row = (await getRow(env, id))!;
  return { lecture_note: listOut(row), created: !existed || existed.deleted_at !== null };
}

export async function deleteLectureNote(env: Env, id: string) {
  const row = await getRow(env, id);
  if (!row) throw new HttpError(404, 'Notes not found');
  await env.DB.prepare('UPDATE lecture_notes SET deleted_at = ? WHERE id = ?').bind(Date.now(), id).run();
  return listOut(row);
}

export async function getLectureNote(env: Env, id: string, withTranscript: boolean) {
  const row = await getRow(env, id);
  if (!row) throw new HttpError(404, 'Notes not found');
  return fullOut(row, withTranscript);
}

export async function listLectureNotes(
  env: Env,
  opts: { q?: string | null; since?: number | null; style?: string | null; course?: string | null; limit?: number } = {},
) {
  const where = ['deleted_at IS NULL'];
  const vals: unknown[] = [];
  if (opts.since) where.push('recorded_at >= ?'), vals.push(opts.since);
  if (opts.style) where.push('style = ?'), vals.push(opts.style);
  if (opts.course) where.push('course = ? COLLATE NOCASE'), vals.push(opts.course);
  if (opts.q) {
    // Every word must appear somewhere (title, notes or transcript), in any order.
    for (const word of opts.q.split(/\s+/).filter(Boolean).slice(0, 8)) {
      const like = `%${word.replace(/[\\%_]/g, (c) => `\\${c}`)}%`;
      where.push("(title LIKE ? ESCAPE '\\' OR notes LIKE ? ESCAPE '\\' OR transcript LIKE ? ESCAPE '\\')");
      vals.push(like, like, like);
    }
  }
  const limit = Math.min(Math.max(opts.limit ?? 20, 1), 100);
  const { results } = await env.DB.prepare(
    `SELECT id, title, style, course, recorded_at, duration_sec, summary, transcript IS NOT NULL AND transcript != '' AS transcript, created_at, updated_at, '' AS notes
     FROM lecture_notes WHERE ${where.join(' AND ')} ORDER BY recorded_at DESC LIMIT ?`,
  )
    .bind(...vals, limit)
    .all<LectureNoteRow>();
  return results.map(listOut);
}

/** Parses the agent's list query (?q=&since=&style=&limit=). */
export function listQuery(url: URL, tz?: string) {
  const p = url.searchParams;
  const limit = p.get('limit');
  const style = p.get('style');
  return {
    q: str(p.get('q'), 'q', 200),
    since: time(p.get('since'), 'since', tz),
    style: style ? oneOf(style, 'style', LECTURE_STYLES, 'general') : null,
    course: str(p.get('course'), 'course', 100),
    limit: limit ? Number.parseInt(limit, 10) || 20 : 20,
  };
}

/**
 * For Note Taker's own sync between the user's devices: everything changed at or after `since`
 * (deletions included, as `deleted: true`), oldest first. Pass `next_since` back next time.
 */
export async function listLectureNotesForSync(env: Env, since: number | null) {
  const from = since ?? 0;
  const PAGE = 200;
  const { results } = await env.DB.prepare(
    `SELECT id, title, style, course, recorded_at, duration_sec, summary, transcript IS NOT NULL AND transcript != '' AS transcript,
            created_at, updated_at, deleted_at, '' AS notes, MAX(updated_at, COALESCE(deleted_at, 0)) AS changed_at
     FROM lecture_notes WHERE MAX(updated_at, COALESCE(deleted_at, 0)) >= ? ORDER BY changed_at ASC LIMIT ?`,
  )
    .bind(from, PAGE + 1)
    .all<LectureNoteRow & { changed_at: number }>();
  const page = results.slice(0, PAGE);
  const last = page.at(-1);
  return {
    lecture_notes: page.map((r) => ({ ...listOut(r), deleted: r.deleted_at != null, changed_at: iso(r.changed_at) })),
    has_more: results.length > PAGE,
    // Resume from the last change seen, or from now when caught up (ties are re-sent, which is harmless).
    next_since: iso(results.length > PAGE && last ? last.changed_at : Date.now()),
  };
}
