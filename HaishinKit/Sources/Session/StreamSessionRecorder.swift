import Foundation

public struct StreamSessionRecorderState: Sendable, Equatable {
    public var statistics: StreamSessionStatistics?
    public var points: [StreamSessionRatePoint] = []
    public var recording = false
    public var limited = false
    public var storageError = false
    public init(statistics: StreamSessionStatistics? = nil, points: [StreamSessionRatePoint] = [], recording: Bool = false, limited: Bool = false, storageError: Bool = false) {
        self.statistics = statistics
        self.points = points
        self.recording = recording
        self.limited = limited
        self.storageError = storageError
    }
}

/// Explicitly opted-in recording. No task is created until start; polling runs only
/// between publication start and closure. The new API's intervals are shared with
/// other getStatistics callers, independently of explicitly driven legacy monitoring.
public actor StreamSessionRecorder {
    public enum Error: Swift.Error { case alreadyRecording, sessionAlreadyActive, invalidInterval }
    public let store: StreamSessionRecordingStore
    public private(set) var state = StreamSessionRecorderState()
    private let intervalNanos: UInt64
    private var subscribers: [UUID: AsyncStream<StreamSessionRecorderState>.Continuation] = [:]
    private var session: (any StreamSession)?
    private var metadata: StreamSessionRecordingMetadata?
    private var capture: (@Sendable () async -> StreamCaptureStatistics?)?
    private var watchTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var lifetime = UUID()
    private var starting = false
    private var open = false
    private var attempt: RecordingAttempt?
    private var broadcastId: String?
    private var epochNanos: Int64 = 0
    private var originMillis: Int64 = 0
    private var storageFailed = false
    private var mediaObserved = false
    private var submissionObserved = false
    private var attachedAt: Int64 = 0
    private var processedSequence: Int64 = 0
    private var stopWaiters: [(sequence: Int64, continuation: CheckedContinuation<Void, Never>)] = []
    private var stoppingTask: Task<Void, Never>?

    public init(store: StreamSessionRecordingStore, interval: TimeInterval = 1) throws {
        guard interval.isFinite, interval >= 0.1, interval <= 3600 else { throw Error.invalidInterval }
        self.store = store
        intervalNanos = UInt64(interval * 1_000_000_000)
    }

    public init(directory: URL, interval: TimeInterval = 1) throws {
        guard interval.isFinite, interval >= 0.1, interval <= 3600 else { throw Error.invalidInterval }
        store = StreamSessionRecordingStore(directory: directory)
        intervalNanos = UInt64(interval * 1_000_000_000)
    }

    deinit { watchTask?.cancel(); pollTask?.cancel() }

    public func updates() -> AsyncStream<StreamSessionRecorderState> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            subscribers[id] = continuation
            continuation.yield(state)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeSubscriber(id) } }
        }
    }

    /// Call before connecting, after awaiting any previous stop. Unsupported custom
    /// sessions may supply no events/statistics; no values are fabricated for them.
    public func start(session: any StreamSession, metadata: StreamSessionRecordingMetadata,
                      capture: (@Sendable () async -> StreamCaptureStatistics?)? = nil) async throws {
        guard !starting, watchTask == nil, attempt == nil else { throw Error.alreadyRecording }
        starting = true
        defer { starting = false }
        let token = UUID()
        lifetime = token
        guard await session.connected == false else { throw Error.sessionAlreadyActive }
        if let latest = await session.recordingCheckpoint(), latest.name != "session_closed" { throw Error.sessionAlreadyActive }
        attachedAt = streamMonotonicTime()
        let events = await session.events()
        guard lifetime == token else { throw CancellationError() }
        self.session = session
        self.metadata = metadata
        self.capture = capture
        processedSequence = 0
        storageFailed = false
        state = .init()
        publish()
        watchTask = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled else { break }
                await self?.consume(event, metadata: metadata, token: token)
            }
        }
    }

    /// Lower-level connection users can submit their own ordered lifecycle events.
    /// Await each call, use the same attempt ID for an attempt, and emit session_closed.
    public func record(_ event: StreamSessionEvent, metadata: StreamSessionRecordingMetadata) async {
        await consume(event, metadata: metadata, token: lifetime)
    }

    /// Explicit manual sampling for clients using Connection/Stream without a Session.
    public func record(_ statistics: StreamSessionStatistics) async {
        await save(statistics, token: lifetime)
    }

    /// Drains the source's latest ordered event before closing owned recording work.
    /// Stops recording only; never closes the caller's network session.
    public func stop() async {
        if let stoppingTask { await stoppingTask.value; return }
        let task = Task { await finishWatching() }
        stoppingTask = task
        await task.value
    }

    private func finishWatching() async {
        if watchTask != nil, let session, let target = await session.recordingCheckpoint(),
           target.timestampNanos >= attachedAt, target.sequence > processedSequence {
            await withCheckedContinuation { stopWaiters.append((target.sequence, $0)) }
        }
        watchTask?.cancel()
        watchTask = nil
        pollTask?.cancel()
        pollTask = nil
        open = false
        lifetime = UUID()
        if let current = attempt {
            let timestamp = streamMonotonicTime()
            let event = StreamSessionEvent(name: "recording_stopped", attemptId: current.attemptId, timestampNanos: timestamp)
            if !storageFailed {
                do {
                    try await store.event(event, attempt: current)
                    try await store.finish(current, status: "interrupted", timestamp: timestamp)
                } catch { storageFailed = true }
            }
            await store.release(current)
        }
        attempt = nil
        broadcastId = nil
        mediaObserved = false
        session = nil
        capture = nil
        state = .init(storageError: storageFailed)
        publish()
        stoppingTask = nil
    }

    private func consume(_ event: StreamSessionEvent, metadata: StreamSessionRecordingMetadata, token: UUID) async {
        guard lifetime == token, event.timestampNanos >= attachedAt else { return }
        defer {
            processedSequence = max(processedSequence, event.sequence)
            let completed = stopWaiters.filter { $0.sequence <= processedSequence }
            stopWaiters.removeAll { $0.sequence <= processedSequence }
            completed.forEach { $0.continuation.resume() }
        }
        if event.name == "connection_attempt" {
            pollTask?.cancel()
            open = false
            if broadcastId == nil {
                broadcastId = UUID().uuidString.lowercased()
                epochNanos = event.timestampNanos
                originMillis = Int64(Date().timeIntervalSince1970 * 1000) - (streamMonotonicTime() - epochNanos) / 1_000_000
                mediaObserved = false
            }
            let current = RecordingAttempt(recordingId: broadcastId!, attemptId: event.attemptId, originMillis: originMillis, epochNanos: epochNanos)
            attempt = current
            self.metadata = metadata
            storageFailed = false
            submissionObserved = false
            do { try await store.begin(current, metadata: metadata, timestamp: event.timestampNanos) } catch { storageFailed = true }
            guard lifetime == token, attempt?.attemptId == current.attemptId else { return }
            state = .init(recording: !storageFailed, storageError: storageFailed)
            publish()
            return
        }
        guard let current = attempt, current.attemptId == event.attemptId else { return }
        if event.name == "session_closed" {
            let wasOpen = open
            open = false
            pollTask?.cancel()
            pollTask = nil
            if !storageFailed {
                do {
                    try await store.event(event, attempt: current, name: "disconnected")
                    try await store.finish(current, status: event.reason == "client_closed" ? "stopped" : (wasOpen ? "disconnected" : "failed"), timestamp: event.timestampNanos)
                } catch { storageFailed = true }
            }
            await store.release(current)
            guard lifetime == token, attempt?.attemptId == current.attemptId else { return }
            attempt = nil
            if event.reason == "client_closed" { broadcastId = nil; mediaObserved = false }
            state = .init(storageError: storageFailed)
            publish()
            return
        }
        var name = event.name
        if name == "media_written" { name = mediaObserved ? "media_send_resumed" : "media_send_started"; mediaObserved = true }
        if !storageFailed {
            do { try await store.event(event, attempt: current, name: name) } catch { storageFailed = true }
        }
        if name == "publish_started" || name == "playback_started" {
            open = true
            if session != nil { schedulePoll(token: token, attemptId: current.attemptId) }
        }
    }

    private func schedulePoll(token: UUID, attemptId: String) {
        pollTask = Task { [weak self, intervalNanos] in
            do { try await Task.sleep(nanoseconds: intervalNanos) } catch { return }
            await self?.poll(token: token, attemptId: attemptId)
        }
    }

    private func poll(token: UUID, attemptId: String) async {
        guard lifetime == token, attempt?.attemptId == attemptId, open, let session else { return }
        if var statistics = await session.getStatistics(resetInterval: true) {
            if let capture { statistics.capture = await capture() }
            guard !Task.isCancelled, lifetime == token, attempt?.attemptId == attemptId, open else { return }
            await save(statistics, token: token)
        }
        if lifetime == token, attempt?.attemptId == attemptId, open { schedulePoll(token: token, attemptId: attemptId) }
    }

    private func save(_ statistics: StreamSessionStatistics, token: UUID) async {
        guard lifetime == token, open, let current = attempt,
              statistics.timestampNanos >= epochNanos else { return }
        if let sourceAttempt = statistics.connectionAttemptId, sourceAttempt != current.attemptId { return }
        if !submissionObserved, statistics.transportLayer == "rtp_pre_srtp", (statistics.totalPacketsSent ?? 0) > 0 {
            submissionObserved = true
            if !storageFailed {
                let event = StreamSessionEvent(name: "rtp_media_submitted", attemptId: current.attemptId, timestampNanos: statistics.timestampNanos)
                do { try await store.event(event, attempt: current) } catch { storageFailed = true }
            }
        }
        var limited = state.limited
        if !storageFailed {
            do {
                limited = try await !store.append(statistics, attempt: current, targetBitrate: statistics.encoding?.configuredVideoBitrate ?? metadata?.targetVideoBitrate ?? 0)
            } catch { storageFailed = true }
        }
        guard lifetime == token, attempt?.attemptId == current.attemptId, open else { return }
        let points = Array((state.points + [.init(elapsedMillis: (statistics.timestampNanos - epochNanos) / 1_000_000, bitrate: statistics.sendBitrate, attemptId: current.attemptId)]).suffix(60))
        state = .init(statistics: statistics, points: points, recording: !storageFailed, limited: limited, storageError: storageFailed)
        publish()
    }

    private func publish() { for continuation in subscribers.values { continuation.yield(state) } }
    private func removeSubscriber(_ id: UUID) { subscribers[id] = nil }
}
