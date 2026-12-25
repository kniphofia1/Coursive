-- Persistent task queue (downloads, transcription).
CREATE TABLE IF NOT EXISTS device.jobs (
  id          TEXT PRIMARY KEY,
  course_id   TEXT NOT NULL,
  lecture_id  TEXT NOT NULL,
  kind        TEXT NOT NULL,             -- video | slides | courseware | transcript | parse
  title       TEXT NOT NULL DEFAULT '',
  state       TEXT NOT NULL,             -- queued | running | paused | done | failed | canceled
  done_bytes  INTEGER NOT NULL DEFAULT 0,
  total_bytes INTEGER NOT NULL DEFAULT 0,
  progress    REAL NOT NULL DEFAULT 0,
  error       TEXT NOT NULL DEFAULT '',
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  desk_owner TEXT NOT NULL DEFAULT '',
  local_transcript INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS device.jobs_by_state ON jobs(state, created_at);

CREATE TABLE IF NOT EXISTS learning.playback (
  lecture_id  TEXT PRIMARY KEY,
  position_ms INTEGER NOT NULL,
  duration_ms INTEGER NOT NULL DEFAULT 0,
  speed       REAL NOT NULL DEFAULT 1,
  updated_at  INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS learning.bookmarks (
  id         INTEGER PRIMARY KEY,
  lecture_id TEXT NOT NULL,
  t_ms       INTEGER NOT NULL,
  label      TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  sync_id TEXT NOT NULL DEFAULT '',
  updated_at INTEGER NOT NULL DEFAULT 0,
  deleted INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS learning.bookmarks_by_lecture ON bookmarks(lecture_id, t_ms);

CREATE TABLE IF NOT EXISTS device.settings (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL                    -- JSON
);

-- Explicit canvas visits are independent of playback position and background reads.
CREATE TABLE IF NOT EXISTS learning.canvas_visits (
  canvas_id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  id TEXT NOT NULL,
  opened_at INTEGER NOT NULL
);

-- Device-local canvas views reported by the foreground app.
CREATE TABLE IF NOT EXISTS device.desk_viewports (
  canvas_id TEXT PRIMARY KEY,
  x REAL NOT NULL, y REAL NOT NULL, width REAL NOT NULL, height REAL NOT NULL
);

-- Ids of applied activity reports, so a retried report is counted once
-- (kept for store.ReportsKept; not mirrored).
CREATE TABLE IF NOT EXISTS device.activity_reports (
  id TEXT PRIMARY KEY,
  at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS learning.course_preferences (
  id TEXT PRIMARY KEY,
  pinned INTEGER NOT NULL,
  hidden INTEGER NOT NULL,
  alias TEXT NOT NULL,
  color TEXT NOT NULL,
  updated_at INTEGER NOT NULL
);

-- Provider-only fields are absent from a portable file inventory. Keep
-- remote URLs on this device and never treat them as installed media.
CREATE TABLE IF NOT EXISTS device.provider_media (
  id TEXT PRIMARY KEY, duration_s INTEGER NOT NULL, thumb TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS device.provider_slides (
  lecture_id TEXT NOT NULL, idx INTEGER NOT NULL, t_sec INTEGER NOT NULL,
  is_key INTEGER NOT NULL, remote_url TEXT NOT NULL, PRIMARY KEY(lecture_id,idx)
);
CREATE TABLE IF NOT EXISTS learning.note_origin (
  id TEXT PRIMARY KEY, created_at INTEGER NOT NULL, pinned INTEGER NOT NULL
);

-- Never exported. A binding is meaningful only on the device that owns it.
CREATE TABLE IF NOT EXISTS device.media_bindings (
  library_id TEXT NOT NULL,
  media_id TEXT NOT NULL,
  path TEXT NOT NULL,
  sha256 TEXT NOT NULL DEFAULT '',
  sample_sha256 TEXT NOT NULL DEFAULT '',
  size INTEGER NOT NULL DEFAULT 0,
  offset_ms INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (library_id, media_id)
);

CREATE TABLE IF NOT EXISTS device.sync_outbox (
  library_id TEXT NOT NULL,
  target_id TEXT NOT NULL,
  object_hash TEXT NOT NULL,
  size INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (library_id, target_id, object_hash)
);

CREATE TABLE IF NOT EXISTS device.sync_cursors (
  library_id TEXT NOT NULL,
  target_id TEXT NOT NULL,
  cursor INTEGER NOT NULL DEFAULT 0,
  receipt TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (library_id, target_id)
);

CREATE TABLE IF NOT EXISTS device.library_checks (
  library_id TEXT PRIMARY KEY,
  verified_version TEXT NOT NULL DEFAULT '',
  pending_rebuild INTEGER NOT NULL DEFAULT 0
);
