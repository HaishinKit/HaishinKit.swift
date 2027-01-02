# Connection recording format v1

Use the same portable SQLite container and timeline in HaishinKit Swift and Kotlin.

## Container

One `<recordingId>.sqlite` file represents one broadcast, including reconnect attempts. The
canonical DDL is `HaishinKit/Sources/Resources/stream-session-recording-v1.sql`, shared with
the Kotlin implementation. SQLite `user_version` is 1. Foreign keys are enabled; UTF-8 text
and 64-bit integers are used. An Android `android_metadata` table is permitted. Journal mode
is an implementation detail. Export must produce a standalone consistent database, not copy
an open WAL file without its committed data.

- `recordings`: one row, keyed by `recording_id`, containing the initial wall-clock anchor,
  codec/protocol labels, current outcome, duration, sample count, sample-mean/peak send bitrate,
  payload accounting and recording-limit flag.
- `records`: append-only observations with `attempt_id`, `record_type`, `elapsed_ns`,
  `timestamp_ms`, optional indexed `send_bitrate`, and complete `payload_json`. The primary-key
  `sequence` breaks same-time ties. Index `(recording_id,elapsed_ns,sequence)` defines the timeline.

UUIDs may contain uppercase or lowercase hexadecimal characters. Writers may normalize them,
but readers must preserve a file's UUID/row identity. Each connection attempt has a fresh UUID;
unexpected reconnect keeps the broadcast UUID. No difference is taken across counter resets.
Readers reject unsupported schema versions. Interrupted files remain usable.

## JSON Lines

Export UTF-8, one JSON object per line, sorted by `elapsedNanos` then SQL `sequence`.
Every record includes `format: "com.haishinkit.stream-session-recording"`, `schemaVersion: 1`,
`type`, `recordingId`, `attemptId`, `recordedAtMillis`, and `elapsedNanos`.

`recordedAtMillis` is Unix milliseconds mapped from the broadcast's original wall-clock anchor;
use explicit `Int64` milliseconds rather than Codable's default `Date` representation.
`elapsedNanos` is the source event's monotonic offset from the broadcast start. Initial queued
events may have a small negative offset. Do not reorder by wall clock or compare absolute
monotonic values between processes/devices. Encoder generations and statistics `timestampNanos`
are process-local opaque values; the root `elapsedNanos` defines the cross-record timeline.

| Type | Additional fields |
| --- | --- |
| `start` | `startedAtMillis`, `protocol`, `videoCodec`, `audioCodec`, `targetVideoBitrate` |
| `event` | `event` identifier, nullable `reason` |
| `sample` | `targetVideoBitrate`, `statistics` with the public `StreamSessionStatistics` field names |
| `end` | Attempt outcome in `status`, broadcast `elapsedMillis`, `sampleCount`, `averageSendBitrate`, `peakSendBitrate`, `limited` |

A broadcast can contain several `end` observations followed by reconnects. Absence of a final
end indicates incomplete recording. Sample-mean bitrate averages recorded observations; it is
not a time-weighted delivery rate over gaps/disconnections.

Rates are bits/second. Durations and feedback ages are milliseconds. Packet-loss fractions use
[0,1]. Bytes/packets are cumulative within their connection/generation. `transportLayer` names
`tcp_transport`, `srt_transport`, or `rtp_pre_srtp`; see <doc:stream-statistics> for exact boundaries.
`encoding` separates configured targets and compressed audio/video output. `capture` represents
the platform's pre-mixing camera callbacks, not compositor/encoder delivery.

Use Swift `Double`/Kotlin `Double` for real rates and SQLite REAL, `Int64`/`Long` for counters
and time. Unknown measurements are null or absent; zero is measured idle. Readers must accept
omitted optional values and ignore additional fields/event identifiers within v1. Receiver
feedback retains its last observation and age; resetting a local interval does not refresh it.

No endpoint URLs, stream names/keys, credentials, device identifiers, raw errors, OS-wide network
statistics, automatic bitrate decisions, or external upload are included.
