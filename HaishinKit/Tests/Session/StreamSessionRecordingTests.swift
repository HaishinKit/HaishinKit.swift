import Foundation
import SQLite3
import Testing
@testable import HaishinKit

@Suite struct StreamSessionRecordingTests {
    private let metadata = StreamSessionRecordingMetadata(protocol: "RTMP", videoCodec: "H.264", audioCodec: "AAC", targetVideoBitrate: 2_000_000)

    private func temporary() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func readsSharedKotlinArchiveAndExportsStandaloneSQLite() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = "00000000-0000-4000-8000-000000000001"
        let fixture = try #require(Bundle.module.url(forResource: "stream-session-recording-v1", withExtension: "sqlite"))
        try FileManager.default.copyItem(at: fixture, to: directory.appendingPathComponent(id + ".sqlite"))
        let store = StreamSessionRecordingStore(directory: directory)
        #expect(try await store.list().first?.id == id)
        let sample = try #require(try await store.sampleAt(id))
        #expect(sample.statistics.totalBytesSent == 1000)
        #expect(sample.statistics.encoding?.video?.bitrate == 7200)
        #expect(sample.statistics.capture == nil)
        #expect(try await store.export(id).prefix(16) == Data("SQLite format 3\0".utf8))
    }

    @Test func sourceCheckpointDrainsRapidReconnectAndTwoDeliberateBroadcasts() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StreamSessionRecordingStore(directory: directory)
        let recorder = try StreamSessionRecorder(store: store, interval: 0.1)
        let session = RecordingSession(uri: URL(string: "rtmp://localhost/live")!, mode: .publish, configuration: nil)
        try await recorder.start(session: session, metadata: metadata)
        try await session.connect({})
        await session.media()
        await session.fail()
        try await session.connect({})
        await session.media()
        try await session.close()
        try await session.connect({})
        await session.media()
        try await session.close()
        await recorder.stop()
        let histories = try await store.list()
        #expect(histories.count == 2)
        #expect(histories.allSatisfy { $0.status == "stopped" })
        var starts = 0
        var resumes = 0
        var attempts = Set<String>()
        for history in histories {
            let events = try await store.events(history.id)
            starts += events.filter { $0.name == "media_send_started" }.count
            resumes += events.filter { $0.name == "media_send_resumed" }.count
            attempts.formUnion(events.map(\.attemptId))
            let lines = String(decoding: try await store.exportJSONLines(history.id), as: UTF8.self).split(separator: "\n")
            let last = try #require(lines.last)
            let object = try #require(try JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any])
            #expect(object["type"] as? String == "end")
        }
        #expect(attempts.count == 3)
        #expect(starts == 2)
        #expect(resumes == 1)
        #expect(await session.readyStateReads == 0)
    }

    @Test func exportsArchiveForTheKotlinReader() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StreamSessionRecordingStore(directory: directory)
        let current = RecordingAttempt(recordingId: "00000000-0000-4000-8000-000000000001", attemptId: UUID().uuidString.lowercased(), originMillis: 1000, epochNanos: 10)
        try await store.begin(current, metadata: metadata, timestamp: 10)
        var value = StreamSessionStatistics(timestampNanos: 1_000_000_010, totalBytesSent: 1000, totalBytesReceived: 200, sendBitrate: 8000, receiveBitrate: 1600, transportLayer: "tcp_transport")
        value.encoding = .init(configuredVideoBitrate: 2_000_000, configuredAudioBitrate: 128_000, encoderVideoTargetBitrate: 2_000_000,
            video: .init(generation: 1, totalBytes: 900, totalOutputBuffers: 30, bitrate: 7200, outputsPerSecond: 30, intervalMillis: 1000))
        #expect(try await store.append(value, attempt: current, targetBitrate: 2_000_000))
        try await store.finish(current, status: "stopped", timestamp: value.timestampNanos)
        let data = try await store.export(current.recordingId)
        #expect(data.prefix(16) == Data("SQLite format 3\0".utf8))
        if let path = ProcessInfo.processInfo.environment["HAISHINKIT_SWIFT_RECORDING_FIXTURE"] {
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
    }

    @Test func pollingIsOptInAndStopsWhileClosed() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = try StreamSessionRecorder(directory: directory, interval: 0.1)
        let session = RecordingSession(uri: URL(string: "rtmp://localhost/live")!, mode: .publish, configuration: nil)
        try await recorder.start(session: session, metadata: metadata)
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(await session.samples == 0)
        try await session.connect({})
        try await waitUntil { await session.samples >= 2 }
        try await session.close()
        await recorder.stop()
        let count = await session.samples
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(await session.samples == count)
        #expect(await recorder.state.recording == false)
    }

    @Test func deallocatingRecorderReleasesInterruptedHistory() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StreamSessionRecordingStore(directory: directory)
        var recorder: StreamSessionRecorder? = try StreamSessionRecorder(store: store)
        await recorder?.record(.init(name: "connection_attempt", attemptId: UUID().uuidString), metadata: metadata)
        #expect(try await store.list().isEmpty)
        recorder = nil
        try await waitUntil { (try? await store.list().count) == 1 }
        let summary = try #require(try await store.list().first)
        #expect(summary.status == "interrupted")
        try await store.delete(summary.id)
    }

    @Test func storeSupportsUppercaseIdsExactTimelineAndPortableExport() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StreamSessionRecordingStore(directory: directory)
        let id = "ABCDEF01-ABCD-4000-8000-ABCDEFABCDEF"
        let current = RecordingAttempt(recordingId: id, attemptId: UUID().uuidString, originMillis: 1000, epochNanos: 10)
        try await store.begin(current, metadata: metadata, timestamp: 10)
        await #expect(throws: StreamSessionRecordingStore.Error.activeRecording) {
            try await store.delete(id.lowercased())
        }
        var statistics = StreamSessionStatistics(timestampNanos: 1_000_456_799, totalBytesSent: 1000, totalBytesReceived: 200, sendBitrate: 8000.5, receiveBitrate: 1600, queuedSendBytes: 50, transportLayer: "tcp_transport")
        statistics.encoding = .init(configuredVideoBitrate: 2_000_000, configuredAudioBitrate: 128_000, encoderVideoTargetBitrate: 1_500_000,
                                    video: .init(generation: 7, totalBytes: 900, totalOutputBuffers: 30, bitrate: 7200, outputsPerSecond: 30, intervalMillis: 1000))
        #expect(try await store.append(statistics, attempt: current, targetBitrate: 2_000_000))
        let closed = StreamSessionEvent(name: "disconnected", attemptId: current.attemptId, timestampNanos: 1_123_456_799, reason: "client_closed")
        try await store.event(closed, attempt: current)
        try await store.finish(current, status: "stopped", timestamp: closed.timestampNanos)
        #expect(try await store.list().first?.id == id)
        let point = try #require(try await store.points(id).first)
        #expect(point.elapsedMillis == 1000)
        #expect(point.elapsedNanos == 1_000_456_789)
        #expect(try await store.sampleAt(id, elapsedNanos: point.elapsedNanos)?.statistics.sendBitrate == 8000.5)
        #expect(try await store.sampleAt(id, elapsedNanos: 500_000_000) == nil)
        let lines = String(decoding: try await store.exportJSONLines(id), as: UTF8.self).split(separator: "\n")
        let rows = try lines.map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        #expect(rows.last?["type"] as? String == "end")
        #expect((rows.last?["elapsedNanos"] as? NSNumber)?.int64Value == 1_123_456_789)
        #expect(try await store.export(id).prefix(16) == Data("SQLite format 3\0".utf8))
    }

    @Test func sqliteReadErrorsCannotProducePartialExportsOrEmptyResults() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID().uuidString
        let file = directory.appendingPathComponent(id).appendingPathExtension("sqlite")
        // Force a runtime error in sqlite3_step after successfully preparing each query.
        let schema = """
        PRAGMA user_version = 1;
        CREATE VIEW records AS SELECT 1 AS sequence, 0 AS timestamp_ms, 0 AS elapsed_ns,
            'id' AS attempt_id, 0 AS send_bitrate, 'sample' AS record_type, '{}' AS payload_json
            WHERE abs(-9223372036854775808) > 0;
        """
        var db: OpaquePointer?
        try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
        let store = StreamSessionRecordingStore(directory: directory)
        await #expect(throws: StreamSessionRecordingStore.Error.unavailable) { try await store.exportJSONLines(id) }
        await #expect(throws: StreamSessionRecordingStore.Error.unavailable) { try await store.sampleAt(id) }
        await #expect(throws: StreamSessionRecordingStore.Error.unavailable) { try await store.points(id) }
    }

    @Test func retentionAndPayloadCapKeepLiveReadsAvailable() async throws {
        let directory = try temporary()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StreamSessionRecordingStore(directory: directory, maximumRecordingBytes: 1, maximumRecordings: 2)
        for index in 0..<3 {
            let attempt = RecordingAttempt(recordingId: UUID().uuidString, attemptId: UUID().uuidString, originMillis: Int64(index), epochNanos: 0)
            try await store.begin(attempt, metadata: metadata, timestamp: 0)
            #expect(try await !store.append(.init(timestampNanos: 10, totalBytesSent: 1, totalBytesReceived: 0, sendBitrate: 10, receiveBitrate: 0), attempt: attempt, targetBitrate: 100))
            try await store.finish(attempt, status: "stopped", timestamp: 20)
        }
        let histories = try await store.list()
        #expect(histories.count == 2)
        #expect(histories.allSatisfy { $0.limited })
        #expect(histories.map(\.startedAtMillis) == [2, 1])
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        for _ in 0..<100 {
            if await predicate() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        Issue.record("Condition did not become true")
    }
}

private actor RecordingSession: StreamSession, StreamSessionStatisticsProvider {
    private let source = StreamSessionEventSource()
    var connected = false
    var samples = 0
    var readyStateReads = 0
    var readyState: AsyncStream<StreamSessionReadyState> { readyStateReads += 1; return AsyncStream { $0.finish() } }
    var stream: any StreamConvertible { fatalError("Statistics must not steal a stream consumer") }
    init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) {}
    func setMaxRetryCount(_ maxRetryCount: Int) {}
    func observeSessionEvents() -> AsyncStream<StreamSessionEvent> { source.subscribe() }
    func latestSessionEvent() -> StreamSessionEvent? { source.latestEvent }
    func connect(_ disconnected: @Sendable @escaping () -> Void) async throws {
        source.begin()
        source.emit("connection_success")
        source.emit("publish_started")
        connected = true
    }
    func media() { if let id = source.attemptId { source.mediaWritten(attemptId: id, timestamp: streamMonotonicTime()) } }
    func fail() { connected = false; source.end(reason: "transport_closed") }
    func close() async throws { source.requestClose(); connected = false; source.end(reason: "client_closed") }
    func sampleStatistics(resetInterval: Bool) -> StreamSessionStatistics? {
        guard connected else { return nil }
        samples += 1
        var result = StreamSessionStatistics(timestampNanos: streamMonotonicTime(), totalBytesSent: Int64(samples * 100), totalBytesReceived: 0, sendBitrate: 8000, receiveBitrate: 0, transportLayer: "tcp_transport")
        result.connectionAttemptId = source.attemptId
        return result
    }
}
