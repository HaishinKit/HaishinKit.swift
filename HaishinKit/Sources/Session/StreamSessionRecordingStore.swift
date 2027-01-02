import Foundation
import SQLite3

/// Initial broadcast settings saved alongside connection attempts.
public struct StreamSessionRecordingMetadata: Codable, Sendable, Equatable {
    /// Transport protocol label without the endpoint or credentials.
    public let `protocol`: String
    /// Video codec name.
    public let videoCodec: String
    /// Audio codec name.
    public let audioCodec: String
    /// Initial target video bitrate in bits per second.
    public let targetVideoBitrate: Int

    /// Describes the initial settings of a broadcast.
    /// - Parameters:
    ///   - protocol: Transport protocol label without the endpoint or credentials.
    ///   - videoCodec: Video codec name.
    ///   - audioCodec: Audio codec name.
    ///   - targetVideoBitrate: Initial target video bitrate in bits per second.
    public init(protocol: String, videoCodec: String, audioCodec: String, targetVideoBitrate: Int) {
        self.protocol = `protocol`
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.targetVideoBitrate = targetVideoBitrate
    }
}

/// Stored totals and outcome for one broadcast, including its retries.
public struct StreamSessionRecordingSummary: Identifiable, Sendable, Equatable {
    /// The UUID string from the recording summary.
    public let id: String
    /// Recording start in milliseconds since the Unix epoch.
    public let startedAtMillis: Int64
    /// Recorded duration in milliseconds.
    public let durationMillis: Int64
    /// Transport protocol label without the endpoint or credentials.
    public let `protocol`: String
    /// Video codec name.
    public let videoCodec: String
    /// Most recent recording outcome.
    public let status: String
    /// Number of stored statistics samples.
    public let sampleCount: Int64
    /// Arithmetic mean of recorded send rates in bits per second.
    public let averageSendBitrate: Double?
    /// Highest recorded send rate in bits per second.
    public let peakSendBitrate: Double?
    /// Whether the recording reached its sample storage limit.
    public let limited: Bool
}

/// A send-rate measurement on the recording timeline.
public struct StreamSessionRatePoint: Sendable, Equatable {
    /// Exact offset in nanoseconds for looking up this sample in the recording.
    public let elapsedNanos: Int64
    /// Whole milliseconds since the recording began, for display.
    public var elapsedMillis: Int64 { elapsedNanos / 1_000_000 }
    /// Measured send rate in bits per second.
    public let bitrate: Double
    /// UUID string identifying one connection attempt.
    public let attemptId: String
}

/// A session snapshot and its position in the recording.
public struct StreamSessionRecordedSample: Sendable, Equatable {
    /// Observation time in milliseconds since the Unix epoch.
    public let timestampMillis: Int64
    /// Nanoseconds since the recording began.
    public let elapsedNanos: Int64
    /// The latest available session measurements.
    public let statistics: StreamSessionStatistics
}

/// A connection event and its position in the recording.
public struct StreamSessionRecordedEvent: Sendable, Equatable {
    /// Observation time in milliseconds since the Unix epoch.
    public let timestampMillis: Int64
    /// Nanoseconds since the recording began.
    public let elapsedNanos: Int64
    /// UUID string identifying one connection attempt.
    public let attemptId: String
    /// Lifecycle event name, such as connection_attempt or session_closed.
    public let name: String
    /// Optional reason code free of endpoint and credential information.
    public let reason: String?
}

struct RecordingAttempt: Sendable {
    let recordingId: String
    let attemptId: String
    let originMillis: Int64
    let epochNanos: Int64
}

/// Owns a directory of portable v1 SQLite files. Share one store between recorders
/// using the same directory, including multiple example windows. No database dependency
/// is added: SQLite3 is supplied by every supported Apple platform.
public actor StreamSessionRecordingStore {
    /// Errors specific to this recording store.
    public enum Error: Swift.Error {
        /// A recording or attempt identifier is invalid.
        case invalidId
        /// The database or a required SQLite operation is unavailable.
        case unavailable
        /// The file uses an unsupported recording schema.
        case unsupportedSchema
        /// The requested recording is still active.
        case activeRecording
        /// The archive is missing required recording data.
        case invalidArchive
    }
    private let directory: URL
    private let maximumRecordingBytes: Int64
    private let maximumTotalBytes: Int64
    private let maximumRecordings: Int
    private var active: [String: String] = [:]

    /// Creates a store. Pruning preserves active recordings.
    /// - Parameters:
    ///   - directory: Directory for local SQLite recordings. Share one store per directory.
    ///   - maximumRecordingBytes: Per-recording sample budget in bytes, clamped to at least one.
    ///   - maximumTotalBytes: Storage budget in bytes for pruning, clamped to at least one.
    ///   - maximumRecordings: Retention count, clamped to at least one.
    public init(directory: URL, maximumRecordingBytes: Int64 = 8 * 1024 * 1024,
                maximumTotalBytes: Int64 = 40 * 1024 * 1024, maximumRecordings: Int = 20) {
        self.directory = directory
        self.maximumRecordingBytes = max(1, maximumRecordingBytes)
        self.maximumTotalBytes = max(1, maximumTotalBytes)
        self.maximumRecordings = max(1, maximumRecordings)
    }

    func begin(_ attempt: RecordingAttempt, metadata: StreamSessionRecordingMetadata, timestamp: Int64) throws {
        guard UUID(uuidString: attempt.attemptId) != nil, attempt.attemptId.count == 36 else { throw Error.invalidId }
        try withDatabase(attempt.recordingId, create: true) { db in
            let exists = try db.scalar("SELECT count(*) FROM recordings WHERE recording_id=?", [attempt.recordingId]) > 0
            if !exists {
                try db.execute("INSERT INTO recordings(recording_id,started_at_ms,protocol,video_codec,audio_codec) VALUES(?,?,?,?,?)",
                               [attempt.recordingId, attempt.originMillis, metadata.protocol, metadata.videoCodec, metadata.audioCodec])
                var start = envelope(attempt, type: "start", timestamp: timestamp)
                start["id"] = attempt.recordingId
                start["startedAtMillis"] = attempt.originMillis
                start["protocol"] = metadata.protocol
                start["videoCodec"] = metadata.videoCodec
                start["audioCodec"] = metadata.audioCodec
                start["targetVideoBitrate"] = metadata.targetVideoBitrate
                try write(start, attempt: attempt, db: db)
            } else {
                try write(eventFields(attempt, name: "reconnect", timestamp: timestamp, reason: nil), attempt: attempt, db: db)
                try db.execute("UPDATE recordings SET status='interrupted' WHERE recording_id=?", [attempt.recordingId])
            }
            try write(eventFields(attempt, name: "connection_attempt", timestamp: timestamp, reason: nil), attempt: attempt, db: db)
        }
        active[attempt.recordingId.lowercased()] = attempt.attemptId
        try prune()
    }

    func append(_ statistics: StreamSessionStatistics, attempt: RecordingAttempt, targetBitrate: Int) throws -> Bool {
        guard active[attempt.recordingId.lowercased()] == attempt.attemptId else { return false }
        return try withDatabase(attempt.recordingId) { db in
            if try db.scalar("SELECT stored_bytes FROM recordings") >= maximumRecordingBytes || db.scalar("SELECT limited FROM recordings") != 0 {
                try db.execute("UPDATE recordings SET limited=1")
                return false
            }
            var fields = envelope(attempt, type: "sample", timestamp: statistics.timestampNanos)
            fields["elapsedMillis"] = (statistics.timestampNanos - attempt.epochNanos) / 1_000_000
            fields["targetVideoBitrate"] = targetBitrate
            fields["statistics"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(statistics))
            try db.transaction {
                try write(fields, attempt: attempt, db: db, bitrate: statistics.sendBitrate)
                try db.execute("UPDATE recordings SET sample_count=sample_count+1,bitrate_sum=bitrate_sum+?,peak_bitrate=max(peak_bitrate,?),duration_ms=max(duration_ms,?)",
                               [statistics.sendBitrate, statistics.sendBitrate, (statistics.timestampNanos - attempt.epochNanos) / 1_000_000])
            }
            return true
        }
    }

    func event(_ event: StreamSessionEvent, attempt: RecordingAttempt, name: String? = nil) throws {
        guard active[attempt.recordingId.lowercased()] == attempt.attemptId else { return }
        try withDatabase(attempt.recordingId) { db in
            try write(eventFields(attempt, name: name ?? event.name, timestamp: event.timestampNanos, reason: event.reason), attempt: attempt, db: db)
        }
    }

    func finish(_ attempt: RecordingAttempt, status: String, timestamp: Int64) throws {
        guard active[attempt.recordingId.lowercased()] == attempt.attemptId else { return }
        defer { active[attempt.recordingId.lowercased()] = nil }
        try withDatabase(attempt.recordingId) { db in
            try db.transaction {
                let count = try db.scalar("SELECT sample_count FROM recordings")
                let sum = try db.double("SELECT bitrate_sum FROM recordings")
                let peak = try db.double("SELECT peak_bitrate FROM recordings")
                var fields = envelope(attempt, type: "end", timestamp: timestamp)
                fields["status"] = status
                fields["elapsedMillis"] = (timestamp - attempt.epochNanos) / 1_000_000
                fields["sampleCount"] = count
                fields["averageSendBitrate"] = count > 0 ? sum / Double(count) as Any : NSNull()
                fields["peakSendBitrate"] = count > 0 ? peak as Any : NSNull()
                fields["limited"] = try db.scalar("SELECT limited FROM recordings") != 0
                try write(fields, attempt: attempt, db: db)
                try db.execute("UPDATE recordings SET status=?,duration_ms=?", [status, (timestamp - attempt.epochNanos) / 1_000_000])
            }
        }
        active[attempt.recordingId.lowercased()] = nil
        try prune()
    }

    func release(_ attempt: RecordingAttempt) {
        if active[attempt.recordingId.lowercased()] == attempt.attemptId { active[attempt.recordingId.lowercased()] = nil }
    }

    /// Lists readable recordings outside active attempts.
    /// - Returns: Recording summaries, newest first.
    /// - Throws: A file error if the directory cannot be read.
    public func list() throws -> [StreamSessionRecordingSummary] {
        try files().filter { active[$0.deletingPathExtension().lastPathComponent.lowercased()] == nil }.compactMap { file in
            try? withDatabase(file.deletingPathExtension().lastPathComponent) { db in
                let query = try db.prepare("SELECT recording_id,started_at_ms,duration_ms,protocol,video_codec,status,sample_count,bitrate_sum,peak_bitrate,limited FROM recordings")
                guard try query.nextRow() else { throw Error.invalidArchive }
                let id = query.text(0)
                guard id == file.deletingPathExtension().lastPathComponent else { throw Error.invalidArchive }
                let count = sqlite3_column_int64(query.pointer, 6)
                return StreamSessionRecordingSummary(id: id, startedAtMillis: sqlite3_column_int64(query.pointer, 1), durationMillis: sqlite3_column_int64(query.pointer, 2),
                    protocol: query.text(3), videoCodec: query.text(4), status: query.text(5), sampleCount: count,
                    averageSendBitrate: count > 0 ? sqlite3_column_double(query.pointer, 7) / Double(count) : nil,
                    peakSendBitrate: count > 0 ? sqlite3_column_double(query.pointer, 8) : nil, limited: sqlite3_column_int(query.pointer, 9) != 0)
            }
        }.sorted { $0.startedAtMillis > $1.startedAtMillis }
    }

    /// Entire timeline, bounded to about 300 peak-preserving graph points.
    /// - Parameter id: The UUID string from the recording summary.
    /// - Returns: Send rates in chronological order.
    /// - Throws: A store or file error if the identifier or recording cannot be read.
    public func points(_ id: String) throws -> [StreamSessionRatePoint] {
        try withDatabase(id) { db in
            let query = try db.prepare("SELECT elapsed_ns,send_bitrate,attempt_id FROM records WHERE record_type='sample' ORDER BY elapsed_ns,sequence")
            var result: [StreamSessionRatePoint] = []
            while try query.nextRow() {
                result.append(.init(elapsedNanos: sqlite3_column_int64(query.pointer, 0), bitrate: sqlite3_column_double(query.pointer, 1), attemptId: query.text(2)))
            }
            guard result.count > 300 else { return result }
            let stride = Int(ceil(Double(result.count) / 300))
            return Swift.stride(from: 0, to: result.count, by: stride).compactMap { start in
                result[start..<min(start + stride, result.count)].max { $0.bitrate < $1.bitrate }
            }
        }
    }

    /// The recorded sample at or before this offset; no interpolation or invented zeroes.
    /// - Parameters:
    ///   - id: The UUID string from the recording summary.
    ///   - elapsedNanos: Inclusive offset from recording start in nanoseconds. Defaults to the last sample.
    /// - Returns: The matching sample or nil if the offset precedes all samples.
    /// - Throws: A store or file error if the identifier or recording cannot be read.
    public func sampleAt(_ id: String, elapsedNanos: Int64 = Int64.max) throws -> StreamSessionRecordedSample? {
        try withDatabase(id) { db in
            let query = try db.prepare("SELECT timestamp_ms,elapsed_ns,payload_json FROM records WHERE record_type='sample' AND elapsed_ns<=? ORDER BY elapsed_ns DESC,sequence DESC LIMIT 1", [elapsedNanos])
            guard try query.nextRow() else { return nil }
            let wrapper = try JSONDecoder().decode(SamplePayload.self, from: Data(query.text(2).utf8))
            return .init(timestampMillis: sqlite3_column_int64(query.pointer, 0), elapsedNanos: sqlite3_column_int64(query.pointer, 1), statistics: wrapper.statistics)
        }
    }

    /// Reads recent lifecycle changes.
    /// - Parameter id: The UUID string from the recording summary.
    /// - Returns: Up to the last 200 events in chronological order.
    /// - Throws: A store or file error if the identifier or recording cannot be read.
    public func events(_ id: String) throws -> [StreamSessionRecordedEvent] {
        try withDatabase(id) { db in
            let query = try db.prepare("SELECT timestamp_ms,elapsed_ns,attempt_id,payload_json FROM records WHERE record_type='event' ORDER BY elapsed_ns DESC,sequence DESC LIMIT 200")
            var result: [StreamSessionRecordedEvent] = []
            while try query.nextRow() {
                let wrapper = try JSONDecoder().decode(EventPayload.self, from: Data(query.text(3).utf8))
                result.append(.init(timestampMillis: sqlite3_column_int64(query.pointer, 0), elapsedNanos: sqlite3_column_int64(query.pointer, 1), attemptId: query.text(2), name: wrapper.event, reason: wrapper.reason))
            }
            return result.reversed()
        }
    }

    /// A standalone SQLite snapshot. Every owned transaction is closed before copying.
    /// - Parameter id: The UUID string from the recording summary.
    /// - Returns: A self-contained SQLite database.
    /// - Throws: A store or file error if the identifier or recording cannot be read.
    public func export(_ id: String) throws -> Data {
        try withDatabase(id) { _ in () }
        return try Data(contentsOf: file(id))
    }

    /// Exports records ordered by elapsed time and sequence.
    /// - Parameter id: The UUID string from the recording summary.
    /// - Returns: UTF-8 JSON objects, one per line.
    /// - Throws: A store or file error if the identifier or recording cannot be read.
    public func exportJSONLines(_ id: String) throws -> Data {
        try withDatabase(id) { db in
            let query = try db.prepare("SELECT payload_json FROM records ORDER BY elapsed_ns,sequence")
            var data = Data()
            while try query.nextRow() { data.append(contentsOf: (query.text(0) + "\n").utf8) }
            return data
        }
    }

    /// Permanently removes an inactive recording.
    /// - Parameter id: The UUID string from the recording summary.
    /// - Throws: A store error for active or invalid identifiers, or a file deletion error.
    public func delete(_ id: String) throws {
        guard active[id.lowercased()] == nil else { throw Error.activeRecording }
        try FileManager.default.removeItem(at: file(id))
    }

    private func envelope(_ attempt: RecordingAttempt, type: String, timestamp: Int64) -> [String: Any] {
        ["format": "com.haishinkit.stream-session-recording", "schemaVersion": 1, "type": type,
         "recordingId": attempt.recordingId, "attemptId": attempt.attemptId,
         "recordedAtMillis": attempt.originMillis + (timestamp - attempt.epochNanos) / 1_000_000,
         "elapsedNanos": timestamp - attempt.epochNanos]
    }

    private func eventFields(_ attempt: RecordingAttempt, name: String, timestamp: Int64, reason: String?) -> [String: Any] {
        var fields = envelope(attempt, type: "event", timestamp: timestamp)
        fields["event"] = name
        if let reason, reason.range(of: "^[A-Za-z0-9_.-]{1,128}$", options: .regularExpression) != nil {
            fields["reason"] = reason
        } else { fields["reason"] = NSNull() }
        return fields
    }

    private func write(_ fields: [String: Any], attempt: RecordingAttempt, db: RecordingDatabase, bitrate: Double? = nil) throws {
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        guard let text = String(data: data, encoding: .utf8) else { throw Error.invalidArchive }
        try db.execute("INSERT INTO records(recording_id,attempt_id,record_type,elapsed_ns,timestamp_ms,send_bitrate,payload_json) VALUES(?,?,?,?,?,?,?)",
                       [attempt.recordingId, attempt.attemptId, fields["type"], fields["elapsedNanos"], fields["recordedAtMillis"], bitrate, text])
        try db.execute("UPDATE recordings SET stored_bytes=stored_bytes+?", [data.count + 1])
    }

    private func file(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil, id.count == 36 else { throw Error.invalidId }
        return directory.appendingPathComponent(id).appendingPathExtension("sqlite")
    }

    private func files() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "sqlite" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
        }
    }

    private func withDatabase<T>(_ id: String, create: Bool = false, _ action: (RecordingDatabase) throws -> T) throws -> T {
        let url = try file(id)
        if create { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        guard create || FileManager.default.fileExists(atPath: url.path) else { throw Error.unavailable }
        let db = try RecordingDatabase(url: url)
        let version = try db.scalar("PRAGMA user_version")
        guard version <= 1 else { throw Error.unsupportedSchema }
        if version == 0 {
            guard create else { throw Error.invalidArchive }
            guard let resource = Bundle.module.url(forResource: "stream-session-recording-v1", withExtension: "sql") else { throw Error.unavailable }
            let sql = try String(contentsOf: resource, encoding: .utf8)
            try db.script(sql)
        }
        return try action(db)
    }

    private func prune() throws {
        let summaries = try list()
        var bytes: Int64 = 0
        for (index, summary) in summaries.enumerated() {
            bytes += try withDatabase(summary.id) { try $0.scalar("SELECT stored_bytes FROM recordings") }
            if index >= maximumRecordings || bytes > maximumTotalBytes { try delete(summary.id) }
        }
    }

    private struct SamplePayload: Decodable { let statistics: StreamSessionStatistics }
    private struct EventPayload: Decodable { let event: String; let reason: String? }
}

private final class RecordingDatabase {
    private var handle: OpaquePointer?
    var pointer: OpaquePointer { handle! }
    init(url: URL) throws {
        var value: OpaquePointer?
        guard sqlite3_open_v2(url.path, &value, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let value else {
            if let value { sqlite3_close(value) }
            throw StreamSessionRecordingStore.Error.unavailable
        }
        handle = value
        sqlite3_busy_timeout(pointer, 2000)
        do { try script("PRAGMA foreign_keys=ON;") } catch { sqlite3_close(value); handle = nil; throw error }
    }
    deinit { if let handle { sqlite3_close(handle) } }
    func script(_ sql: String) throws {
        guard sqlite3_exec(pointer, sql, nil, nil, nil) == SQLITE_OK else { throw StreamSessionRecordingStore.Error.unavailable }
    }
    func prepare(_ sql: String, _ values: [Any?] = []) throws -> RecordingStatement { try .init(database: pointer, sql: sql, values: values) }
    func execute(_ sql: String, _ values: [Any?] = []) throws {
        let statement = try prepare(sql, values)
        guard sqlite3_step(statement.pointer) == SQLITE_DONE else { throw StreamSessionRecordingStore.Error.unavailable }
    }
    func scalar(_ sql: String, _ values: [Any?] = []) throws -> Int64 {
        let query = try prepare(sql, values)
        guard try query.nextRow() else { throw StreamSessionRecordingStore.Error.invalidArchive }
        return sqlite3_column_int64(query.pointer, 0)
    }
    func double(_ sql: String) throws -> Double {
        let query = try prepare(sql)
        guard try query.nextRow() else { throw StreamSessionRecordingStore.Error.invalidArchive }
        return sqlite3_column_double(query.pointer, 0)
    }
    func transaction(_ action: () throws -> Void) throws {
        try script("BEGIN IMMEDIATE")
        do { try action(); try script("COMMIT") } catch { try? script("ROLLBACK"); throw error }
    }
}

private final class RecordingStatement {
    private var handle: OpaquePointer?
    var pointer: OpaquePointer { handle! }
    init(database: OpaquePointer, sql: String, values: [Any?]) throws {
        var value: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &value, nil) == SQLITE_OK, let value else { throw StreamSessionRecordingStore.Error.unavailable }
        var completed = false
        defer { if !completed { sqlite3_finalize(value) } }
        for (index, item) in values.enumerated() {
            let position = Int32(index + 1)
            let result: Int32
            switch item {
            case let text as String: result = text.withCString { sqlite3_bind_text(value, position, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            case let integer as Int64: result = sqlite3_bind_int64(value, position, integer)
            case let integer as Int: result = sqlite3_bind_int64(value, position, Int64(integer))
            case let number as Double: result = sqlite3_bind_double(value, position, number)
            case nil: result = sqlite3_bind_null(value, position)
            default: throw StreamSessionRecordingStore.Error.invalidArchive
            }
            guard result == SQLITE_OK else { throw StreamSessionRecordingStore.Error.unavailable }
        }
        handle = value
        completed = true
    }
    deinit { if let handle { sqlite3_finalize(handle) } }
    func nextRow() throws -> Bool {
        switch sqlite3_step(pointer) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case SQLITE_CORRUPT, SQLITE_NOTADB: throw StreamSessionRecordingStore.Error.invalidArchive
        default: throw StreamSessionRecordingStore.Error.unavailable
        }
    }

    func text(_ column: Int32) -> String { sqlite3_column_text(pointer, column).map { String(cString: $0) } ?? "" }
}
