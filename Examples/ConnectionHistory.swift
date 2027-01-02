import Foundation
import HaishinKit
import SwiftUI
import Combine
#if !os(tvOS)
import UniformTypeIdentifiers
#endif

// Multiple destinations can share a mixer. Keep each recorder's capture interval independent.
private actor RecordingCaptureSampler {
    private var previous: (generation: Int64, completed: Int64, time: UInt64)?

    func sample(_ mixer: MediaMixer) async -> StreamCaptureStatistics? {
        guard var value = await mixer.getCaptureStatistics(resetInterval: false) else {
            previous = nil
            return nil
        }
        let now = DispatchTime.now().uptimeNanoseconds
        value.completedRequestsPerSecond = nil
        if let previous, previous.generation == value.generation, now > previous.time,
           value.completedRequests >= previous.completed {
            value.completedRequestsPerSecond = Double(value.completedRequests - previous.completed) * 1_000_000_000 / Double(now - previous.time)
        }
        previous = (value.generation, value.completedRequests, now)
        return value
    }
}

/// Shared store protects active broadcasts when several studio windows are open.
@MainActor
final class ConnectionHistoryModel: ObservableObject {
    static let store = StreamSessionRecordingStore(directory: historyDirectory)
    private static var historyDirectory: URL {
        #if os(tvOS)
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        #else
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
        return root.appendingPathComponent("HaishinKit/ConnectionHistory", isDirectory: true)
    }
    @Published private(set) var state = StreamSessionRecorderState()
    @Published private(set) var histories: [StreamSessionRecordingSummary] = []
    @Published var issue: String?
    private let recorder = try! StreamSessionRecorder(store: ConnectionHistoryModel.store)
    private var updatesTask: Task<Void, Never>?
    private var monitorTask: Task<Void, Never>?
    private var manualAttempt: String?
    private var manualMetadata: StreamSessionRecordingMetadata?

    init() {
        let recorder = self.recorder
        updatesTask = Task { [weak self] in
            for await state in await recorder.updates() {
                guard !Task.isCancelled else { return }
                await self?.apply(state)
            }
        }
    }

    deinit { updatesTask?.cancel(); monitorTask?.cancel() }

    private func apply(_ state: StreamSessionRecorderState) async {
        self.state = state
        if !state.recording { await refresh() }
    }

    func watch(_ session: any StreamSession, protocolName: String, mixer: MediaMixer) async {
        await stop()
        // The application owns cadence; the library never starts this legacy driver.
        monitorTask = Task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                _ = await session.updateStatistics(resetInterval: true)
            }
        }
        let metadata = await metadata(for: session.stream, protocolName: protocolName)
        do {
            let sampler = RecordingCaptureSampler()
            try await recorder.start(session: session, metadata: metadata) {
                await sampler.sample(mixer)
            }
        } catch { issue = historyText("Could not start saving statistics.") }
    }

    func beginManual(stream: any StreamConvertible, protocolName: String) async {
        await stop()
        manualAttempt = UUID().uuidString.lowercased()
        manualMetadata = await metadata(for: stream, protocolName: protocolName)
        await event("connection_attempt")
    }

    func event(_ name: String, reason: String? = nil) async {
        guard let manualAttempt, let manualMetadata else { return }
        let event = StreamSessionEvent(name: name, attemptId: manualAttempt, reason: reason)
        await recorder.record(event, metadata: manualMetadata)
        if name == "session_closed" { self.manualAttempt = nil }
    }

    func sample(_ statistics: StreamSessionStatistics, stream: any StreamConvertible, mixer: MediaMixer) async {
        guard let id = manualAttempt else { return }
        var value = statistics
        value.encoding = await stream.getEncodingStatistics(resetInterval: true)
        value.capture = await mixer.getCaptureStatistics(resetInterval: true)
        guard manualAttempt == id else { return }
        await recorder.record(value)
    }

    func stop() async {
        monitorTask?.cancel()
        monitorTask = nil
        await recorder.stop()
        manualAttempt = nil
        await refresh()
    }

    func refresh() async {
        do { histories = try await Self.store.list() } catch { issue = historyText("Could not read history.") }
    }

    func delete(_ id: String) async {
        do { try await Self.store.delete(id); await refresh() } catch { issue = historyText("Could not delete history.") }
    }

    private func metadata(for stream: any StreamConvertible, protocolName: String) async -> StreamSessionRecordingMetadata {
        let video = await stream.videoSettings
        let audio = await stream.audioSettings
        let codec = video.codec ?? (video.profileLevel.contains("HEVC") ? .hevc : .h264)
        let videoCodec: String
        switch codec {
        case .h264: videoCodec = "H.264"
        case .hevc: videoCodec = "HEVC"
        case .vp8: videoCodec = "VP8"
        case .vp9: videoCodec = "VP9"
        case .av1: videoCodec = "AV1"
        default: videoCodec = String(format: "0x%08X", codec.rawValue)
        }
        return .init(protocol: protocolName, videoCodec: videoCodec,
                     audioCodec: String(describing: audio.format).uppercased(), targetVideoBitrate: video.bitRate)
    }
}

struct ConnectionHistoryButton: View {
    @ObservedObject var model: ConnectionHistoryModel
    @State private var showing = false
    var body: some View {
        Button { showing = true } label: { Label(historyText("History"), systemImage: "clock.arrow.circlepath") }
            .sheet(isPresented: $showing) { ConnectionHistoryView(model: model) }
    }
}

struct ConnectionStatisticsBadge: View {
    @ObservedObject var model: ConnectionHistoryModel
    var body: some View {
        HStack(spacing: 12) {
            if let statistics = model.state.statistics {
                Label(rate(statistics.sendBitrate), systemImage: "arrow.up.right")
                if let fps = statistics.encoding?.video?.outputsPerSecond { Text(String(format: "%.1f fps", fps)) }
            }
            if model.state.storageError { Label(historyText("Not saved"), systemImage: "exclamationmark.triangle") }
            else if model.state.limited { Text(historyText("Live only · recording limit")) }
        }.font(.caption.monospacedDigit())
    }
}

private struct ConnectionHistoryView: View {
    @ObservedObject var model: ConnectionHistoryModel
    @Environment(\.dismiss) private var dismiss
    @State private var selected: StreamSessionRecordingSummary?
    @State private var deleting: StreamSessionRecordingSummary?
    @State private var showingCurrent = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(historyText("Broadcast history")).font(.title2.bold())
                Spacer()
                Button(historyText("Done")) { dismiss() }
            }.padding()
            #if os(tvOS)
            Text(historyText("tvOS may clear stored history between app launches.")).font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            #endif
            if selected == nil, let statistics = model.state.statistics {
                #if os(tvOS)
                Button(historyText("Current broadcast")) { showingCurrent.toggle() }
                if showingCurrent { currentStatistics(statistics) }
                #else
                DisclosureGroup(historyText("Current broadcast")) {
                    currentStatistics(statistics)
                }.padding(.horizontal)
                #endif
            }
            if let selected {
                HStack {
                    Button { self.selected = nil } label: { Label(historyText("Back"), systemImage: "chevron.left") }
                    Spacer()
                    Button(role: .destructive) { deleting = selected } label: { Label(historyText("Delete"), systemImage: "trash") }
                }.padding(.horizontal)
                ConnectionRecordingDetail(summary: selected)
            } else {
                if model.histories.isEmpty { Text(historyText("No completed broadcasts yet.")).foregroundStyle(.secondary).padding() }
                List(model.histories) { history in
                    Button { selected = history } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(Date(timeIntervalSince1970: Double(history.startedAtMillis) / 1000).formatted(date: .abbreviated, time: .shortened)).font(.headline)
                            Text("\(history.protocol) · \(history.videoCodec) · \(historyText(history.status))")
                            Text("\(duration(history.durationMillis)) · \(rate(history.averageSendBitrate))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.padding(.vertical, 4)
                    }.buttonStyle(.plain)
                }
            }
            if let issue = model.issue { Text(issue).foregroundStyle(.secondary).padding() }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 760, minHeight: 400, idealHeight: 640)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        .task { await model.refresh() }
        .confirmationDialog(historyText("Delete this broadcast history?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(historyText("Delete"), role: .destructive) {
                if let deleting { Task { await model.delete(deleting.id); selected = nil } }
                deleting = nil
            }
        }
    }

    private func currentStatistics(_ statistics: StreamSessionStatistics) -> some View {
        ScrollView {
            ConnectionRateGraph(points: model.state.points,
                durationMillis: model.state.points.last?.elapsedMillis ?? 1,
                startMillis: model.state.points.first?.elapsedMillis ?? 0).frame(height: 80)
            ConnectionStatisticsDetails(statistics: statistics).padding(.vertical)
        }.frame(maxHeight: 260)
    }
}

private struct ConnectionRecordingDetail: View {
    let summary: StreamSessionRecordingSummary
    @State private var points: [StreamSessionRatePoint] = []
    @State private var events: [StreamSessionRecordedEvent] = []
    @State private var sample: StreamSessionRecordedSample?
    #if os(tvOS)
    @State private var selectedNanos = Int64.max
    #else
    @State private var elapsed: Double = 0
    private var selectedNanos: Int64 {
        elapsed >= Double(summary.durationMillis) ? .max : Int64(elapsed * 1_000_000)
    }
    #endif
    @State private var loaded = false
    @State private var issue: String?
    #if !os(tvOS)
    @State private var document = HistoryDocument(data: Data())
    @State private var exporting = false
    @State private var exportType = UTType.data
    @State private var filename = ""
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("\(summary.protocol) · \(summary.videoCodec)").font(.title3.bold())
                    Spacer()
                    #if !os(tvOS)
                    Menu(historyText("Export")) {
                        Button("SQLite") { export(json: false) }
                        Button("JSON Lines") { export(json: true) }
                    }
                    #endif
                }
                if !loaded { ProgressView() }
                ConnectionRateGraph(points: points, durationMillis: summary.durationMillis)
                    .frame(height: 120).foregroundStyle(.teal)
                if points.isEmpty { Text(historyText("No measured samples.")).foregroundStyle(.secondary) }
                else {
                    #if os(tvOS)
                    HStack {
                        Button(historyText("Earlier")) { selectPoint(-1) }
                        Button(historyText("Later")) { selectPoint(1) }
                    }
                    #else
                    Slider(value: $elapsed, in: 0...max(1, Double(summary.durationMillis)), step: min(1000, max(1, Double(summary.durationMillis))))
                    #endif
                    Text("\(historyText("Recorded at")) \(duration(sample.map { $0.elapsedNanos / 1_000_000 } ?? 0))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(historyText("Shows the last sample at or before this time. Gaps are not interpolated."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let sample { ConnectionStatisticsDetails(statistics: sample.statistics) }
                if summary.limited { Text(historyText("The recording limit was reached. Later live samples were not saved.")).foregroundStyle(.secondary) }
                Text(historyText("Connection events")).font(.headline)
                ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                    HStack(alignment: .top) {
                        Text(duration(event.elapsedNanos / 1_000_000)).font(.caption.monospacedDigit()).frame(minWidth: 52, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(historyText(event.name))
                            if let reason = event.reason { Text(historyText(reason)).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
                if let issue { Text(issue).foregroundStyle(.secondary) }
            }.padding()
        }
        .task(id: summary.id) {
            do {
                points = try await ConnectionHistoryModel.store.points(summary.id)
                events = try await ConnectionHistoryModel.store.events(summary.id)
                sample = try await ConnectionHistoryModel.store.sampleAt(summary.id)
                #if !os(tvOS)
                elapsed = Double(summary.durationMillis)
                #endif
            } catch { issue = historyText("Could not read history.") }
            loaded = true
        }
        .task(id: selectedNanos) {
            guard loaded else { return }
            do {
                try await Task.sleep(nanoseconds: 120_000_000)
                let selected = try await ConnectionHistoryModel.store.sampleAt(summary.id, elapsedNanos: selectedNanos)
                if !Task.isCancelled { sample = selected }
            } catch is CancellationError { } catch { issue = historyText("Could not read history.") }
        }
        #if !os(tvOS)
        .fileExporter(isPresented: $exporting, document: document, contentType: exportType, defaultFilename: filename) { result in
            if case .failure = result { issue = historyText("Could not export history.") }
        }
        #endif
    }

    #if os(tvOS)
    private func selectPoint(_ direction: Int) {
        guard !points.isEmpty else { return }
        let current = points.lastIndex { $0.elapsedNanos <= selectedNanos } ?? 0
        selectedNanos = points[min(points.count - 1, max(0, current + direction))].elapsedNanos
    }
    #else
    private func export(json: Bool) {
        Task {
            do {
                let data: Data
                if json { data = try await ConnectionHistoryModel.store.exportJSONLines(summary.id) }
                else { data = try await ConnectionHistoryModel.store.export(summary.id) }
                document = HistoryDocument(data: data)
                exportType = json ? .plainText : (UTType(filenameExtension: "sqlite") ?? .data)
                filename = summary.id + (json ? ".jsonl" : ".sqlite")
                exporting = true
            } catch { issue = historyText("Could not export history.") }
        }
    }
    #endif
}

private struct ConnectionStatisticsDetails: View {
    let statistics: StreamSessionStatistics
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 16) {
            metric("Network TX", rate(statistics.sendBitrate))
            metric("Video target", statistics.encoding.map { rate(Double($0.configuredVideoBitrate)) } ?? "—")
            metric("Encoder target", statistics.encoding.map { rate(Double($0.encoderVideoTargetBitrate)) } ?? "—")
            metric("Encoded video", rate(statistics.encoding?.video?.bitrate))
            metric("Encoded audio", rate(statistics.encoding?.audio?.bitrate))
            metric("Camera input FPS", number(statistics.capture?.completedRequestsPerSecond))
            metric("Encoder output FPS", number(statistics.encoding?.video?.outputsPerSecond))
            metric("RTT", number(statistics.roundTripTimeMillis, suffix: " ms"))
            metric("Send queue", statistics.queuedSendBytes.map { String(format: "%.1f KB", Double($0) / 1024) } ?? "—")
            metric("Estimated bitrate", rate(statistics.estimatedAvailableBitrate.map(Double.init)))
            metric("Reported loss", (statistics.videoPacketsLost ?? statistics.totalPacketsLostOnSend).map(String.init) ?? "—")
            metric("Retransmissions", statistics.totalPacketsRetransmitted.map(String.init) ?? "—")
            metric("Feedback age", statistics.receiverReportAgeMillis.map { "\($0) ms" } ?? "—")
        }
    }
    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(historyText(title)).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit())
        }
    }
}

private struct ConnectionRateGraph: View {
    let points: [StreamSessionRatePoint]
    let durationMillis: Int64
    var startMillis: Int64 = 0
    var body: some View {
        Canvas { context, size in
            guard let peak = points.map(\.bitrate).max(), peak > 0 else { return }
            var path = Path()
            var previous: String?
            for point in points {
                let position = CGPoint(x: Double(point.elapsedMillis - startMillis) / Double(max(1, durationMillis - startMillis)) * size.width,
                                       y: size.height - point.bitrate / peak * size.height)
                if previous == point.attemptId { path.addLine(to: position) } else { path.move(to: position) }
                previous = point.attemptId
            }
            context.stroke(path, with: .color(.teal), lineWidth: 2)
        }
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
    }
}

#if !os(tvOS)
private struct HistoryDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
#endif

private func historyText(_ key: String) -> String {
    String(localized: String.LocalizationValue(key), table: "ConnectionHistory")
}
private func rate(_ value: Double?) -> String { value.map { String(format: "%.0f kbps", $0 / 1000) } ?? "—" }
private func number(_ value: Double?, suffix: String = "") -> String { value.map { String(format: "%.1f", $0) + suffix } ?? "—" }
private func duration(_ milliseconds: Int64) -> String {
    let seconds = max(0, milliseconds / 1000)
    return String(format: "%02lld:%02lld", seconds / 60, seconds % 60)
}
