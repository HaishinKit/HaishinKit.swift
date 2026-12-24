import AppKit
import AVFoundation
import HaishinKit
import SwiftUI
import UniformTypeIdentifiers

/// Records the mixed preview independently of network publishing.
@MainActor
final class MacRecordingController: ObservableObject {
    enum State { case idle, starting, recording, stopping }
    @Published private(set) var state: State = .idle
    @Published private(set) var issue: String?
    @Published private(set) var latestFile: URL?
    @Published private(set) var startedAt: Date?
    @Published private(set) var isSaving = false
    var isActive: Bool { state != .idle }
    var isTransitioning: Bool { state == .starting || state == .stopping }
    private final class WeakRecording {
        weak var value: MacRecordingController?
        init(_ value: MacRecordingController) { self.value = value }
    }
    private static var instances: [WeakRecording] = []
    static var activeRecordings: [MacRecordingController] { instances.compactMap(\.value).filter(\.isActive) }
    static func finishActiveRecordings() async {
        for recording in activeRecordings { await recording.finish() }
    }
    private let recorder = StreamRecorder()
    private let directory: URL
    private var operation: Task<Void, Never>?
    private var errors: Task<Void, Never>?
    private var sourceMonitor: Task<Void, Never>?
    private var mixer: MediaMixer?
    private var candidate: URL?
    private var includesAudio = false

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HaishinKit/Recordings", isDirectory: true)
        Self.instances.removeAll { $0.value == nil }
        Self.instances.append(WeakRecording(self))
    }

    func start(mixer: MediaMixer, size: CGSize, audio: Bool, dynamicRange: DynamicRangeMode) {
        guard state == .idle else { return }
        issue = nil
        guard dynamicRange == .sdr else {
            issue = String(localized: "Recording currently supports SDR. Turn off Mixer HDR before recording.")
            return
        }
        guard size.width.isFinite, size.height.isFinite, size.width >= 2, size.height >= 2,
              size.width <= 8192, size.height <= 8192,
              size.width.rounded() == size.width, size.height.rounded() == size.height,
              Int(size.width).isMultiple(of: 2), Int(size.height).isMultiple(of: 2) else {
            issue = String(localized: "Recording requires even canvas dimensions from 2 to 8192 pixels.")
            return
        }
        state = .starting
        self.mixer = mixer
        includesAudio = audio
        operation = Task { [self] in
            var url: URL?
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let output = directory.appendingPathComponent("HaishinKit-\(UUID().uuidString).mp4")
                url = output
                candidate = output
                var settings: [AVMediaType: [String: any Sendable]] = [
                    .video: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                        AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false] as [String: any Sendable]]
                ]
                if audio { settings[.audio] = [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2] }
                let stream = await recorder.error
                try await recorder.startRecording(output, settings: settings)
                try Task.checkCancellation()
                await mixer.addOutput(recorder)
                try Task.checkCancellation()
                startedAt = Date()
                state = .recording
                sourceMonitor = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        guard let self, self.state == .recording else { return }
                        if await !mixer.isRunning {
                            self.issue = String(localized: "Recording stopped because the capture source stopped.")
                            await self.finish()
                            return
                        }
                    }
                }
                errors = Task { [weak self] in
                    for await error in stream {
                        guard let self, !Task.isCancelled, self.state == .recording else { return }
                        self.issue = String(localized: "Recording failed: \(String(describing: error))")
                        await self.finish()
                        return
                    }
                }
            } catch {
                await mixer.removeOutput(recorder)
                if await recorder.isRecording { _ = try? await recorder.stopRecording() }
                if let url { try? FileManager.default.removeItem(at: url) }
                if !(error is CancellationError) { issue = error.localizedDescription }
                candidate = nil
                self.mixer = nil
                state = .idle
            }
        }
    }

    func finish() async {
        if state == .starting {
            operation?.cancel()
            await operation?.value
            return
        }
        if state == .stopping { await operation?.value; return }
        guard state == .recording, let mixer else { return }
        state = .stopping
        operation = Task {
            errors?.cancel(); errors = nil
            sourceMonitor?.cancel(); sourceMonitor = nil
            await mixer.removeOutput(recorder)
            do {
                let url = try await recorder.stopRecording()
                let asset = AVURLAsset(url: url)
                let videos = try await asset.loadTracks(withMediaType: .video)
                let audios = try await asset.loadTracks(withMediaType: .audio)
                let duration = try await asset.load(.duration)
                guard !videos.isEmpty, duration.isNumeric, duration.seconds > 0, !includesAudio || !audios.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                latestFile = url
            } catch {
                if let candidate { try? FileManager.default.removeItem(at: candidate) }
                if issue == nil { issue = String(localized: "Couldn't finish recording. Check that the selected video and audio inputs are producing samples. \(error.localizedDescription)") }
            }
            candidate = nil
            self.mixer = nil
            startedAt = nil
            state = .idle
        }
        await operation?.value
    }

    func openFolder() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(directory)
        } catch { issue = error.localizedDescription }
    }

    func saveCopy() async {
        guard !isSaving, let source = latestFile else { return }
        isSaving = true
        defer { isSaving = false }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = source.lastPathComponent
        panel.canCreateDirectories = true
        guard await panel.begin() == .OK, let destination = panel.url else { return }
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        do {
            try await Task.detached(priority: .utility) {
                let fm = FileManager.default
                let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
                defer { try? fm.removeItem(at: staging) }
                let copy = staging.appendingPathComponent(source.lastPathComponent)
                try fm.copyItem(at: source, to: copy)
                if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: copy) }
                else { try fm.moveItem(at: copy, to: destination) }
            }.value
        } catch { issue = String(localized: "Couldn't export recording: \(error.localizedDescription)") }
    }
}

/// Wait for MP4 finalization when quitting instead of exiting mid-write.
@MainActor
final class MacRecordingAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !MacRecordingController.activeRecordings.isEmpty else { return .terminateNow }
        Task {
            await MacRecordingController.finishActiveRecordings()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
