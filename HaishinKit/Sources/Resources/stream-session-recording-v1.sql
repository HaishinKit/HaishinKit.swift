-- Shared Swift/Kotlin connection recording schema. UTF-8; version 1.
PRAGMA foreign_keys=ON;
CREATE TABLE IF NOT EXISTS recordings (recording_id TEXT PRIMARY KEY, started_at_ms INTEGER NOT NULL, protocol TEXT NOT NULL, video_codec TEXT NOT NULL, audio_codec TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'interrupted', duration_ms INTEGER NOT NULL DEFAULT 0, sample_count INTEGER NOT NULL DEFAULT 0, bitrate_sum REAL NOT NULL DEFAULT 0, peak_bitrate REAL NOT NULL DEFAULT 0, stored_bytes INTEGER NOT NULL DEFAULT 0, limited INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS records (sequence INTEGER PRIMARY KEY AUTOINCREMENT, recording_id TEXT NOT NULL REFERENCES recordings(recording_id) ON DELETE CASCADE, attempt_id TEXT NOT NULL, record_type TEXT NOT NULL, elapsed_ns INTEGER NOT NULL, timestamp_ms INTEGER NOT NULL, send_bitrate REAL, payload_json TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS records_timeline ON records(recording_id, elapsed_ns, sequence);
PRAGMA user_version=1;
