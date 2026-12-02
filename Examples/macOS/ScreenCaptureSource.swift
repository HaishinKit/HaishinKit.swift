import AVFoundation
import HaishinKit
@preconcurrency import ScreenCaptureKit
import SwiftUI

enum ScreenSharingFrame: @unchecked Sendable {
    case image(CMSampleBuffer)
    case blank
}

/// One independently owned system capture. The interface also permits device-free lifecycle tests.
@MainActor
protocol ScreenSharingSession: AnyObject {
    var stream: SCStream? { get }
    var frames: AsyncStream<ScreenSharingFrame> { get }
    var didStop: ((Error) -> Void)? { get set }
    func start() async throws
    func update(_ filter: SCContentFilter) async throws
    func setFrameRate(_ value: Int) async throws
    func stop() async throws
}

@MainActor
private final class NativeScreenSharingSession: NSObject, ScreenSharingSession, SCStreamDelegate {
    private(set) var stream: SCStream?
    let frames: AsyncStream<ScreenSharingFrame>
    var didStop: ((Error) -> Void)?
    private let configuration = SCStreamConfiguration()
    private let output: ScreenCaptureOutput

    init(filter: SCContentFilter, frameRate: Int) throws {
        let channel = AsyncStream<ScreenSharingFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        frames = channel.stream
        output = ScreenCaptureOutput(continuation: channel.continuation)
        super.init()
        configuration.width = 1280
        configuration.height = 720
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(frameRate))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 3
        configuration.showsCursor = true
        configuration.capturesAudio = false
        configuration.scalesToFit = true
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "com.haishinkit.screen-capture"))
        self.stream = stream
    }

    func start() async throws { try await stream?.startCapture() }
    func update(_ filter: SCContentFilter) async throws { try await stream?.updateContentFilter(filter) }
    func setFrameRate(_ value: Int) async throws {
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(value))
        try await stream?.updateConfiguration(configuration)
    }
    func stop() async throws {
        defer { output.continuation.finish() }
        try await stream?.stopCapture()
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in self?.didStop?(error) }
    }
}

/// Owns independent window/display streams without replacing camera tracks.
@MainActor
final class ScreenCaptureSource: NSObject, ObservableObject {
    struct Sharing: Identifiable, Equatable {
        enum State { case starting, sharing }
        let id: UUID
        let track: UInt8
        var title: String
        var state: State
    }
    private final class Capture {
        let session: any ScreenSharingSession
        let start: Task<Void, Error>
        var consumer: Task<Void, Never>?
        var update: Task<Void, Never>?
        var refresh: Task<Void, Never>?
        var latestFrame: CMSampleBuffer?
        init(_ session: any ScreenSharingSession) {
            self.session = session
            start = Task { try await session.start() }
        }
    }
    private enum Selection { case add, change(UUID) }
    // The system picker is process-wide; only the requesting window owns a new selection.
    private static weak var pickerOwner: ScreenCaptureSource?
    private final class WeakSource {
        weak var value: ScreenCaptureSource?
        init(_ value: ScreenCaptureSource) { self.value = value }
    }
    private static var sources: [WeakSource] = []
    @Published private(set) var sharings: [Sharing] = []
    @Published private(set) var isBusy = false
    @Published private(set) var pickerPresented = false
    @Published private(set) var errorMessage: String?
    var isCapturing: Bool { !sharings.isEmpty }
    var trackIDs: Set<UInt8> { Set(sharings.map(\.track)).union(retiring.values.map(\.track)) }
    var reservedTracks: Set<UInt8> = [0]
    var isEnabled = true
    private(set) var frameRate = 30
    private let mixer: MediaMixer
    private let makeSession: @MainActor (SCContentFilter, Int) throws -> any ScreenSharingSession
    private var captures: [UUID: Capture] = [:]
    private var retiring: [UUID: (track: UInt8, task: Task<Void, Never>)] = [:]
    private var observing = false
    private var active = true
    private var selection: Selection?
    private var revision = 0
    private var stopping: Task<Void, Never>?

    init(mixer: MediaMixer, makeSession: @escaping @MainActor (SCContentFilter, Int) throws -> any ScreenSharingSession = { try NativeScreenSharingSession(filter: $0, frameRate: $1) }) {
        self.mixer = mixer
        self.makeSession = makeSession
        super.init()
        Self.sources.removeAll { $0.value == nil }
        Self.sources.append(WeakSource(self))
    }

    func chooseContent(id: UUID? = nil) {
        guard isEnabled, !pickerPresented, !isBusy else { return }
        if let id, captures[id] == nil { return }
        active = true
        errorMessage = nil
        let picker = SCContentSharingPicker.shared
        if !observing { picker.add(self); observing = true }
        if let previous = Self.pickerOwner, previous !== self {
            previous.selection = nil
            previous.pickerPresented = false
        }
        Self.pickerOwner = self
        selection = id.map(Selection.change) ?? .add
        pickerPresented = true
        var configuration = SCContentSharingPickerConfiguration()
        configuration.allowedPickerModes = [.singleDisplay, .singleWindow, .singleApplication]
        if let bundleID = Bundle.main.bundleIdentifier { configuration.excludedBundleIDs = [bundleID] }
        picker.defaultConfiguration = configuration
        picker.maximumStreamCount = 254
        picker.isActive = true
        if let id, let stream = captures[id]?.session.stream { picker.present(for: stream) }
        else { picker.present() }
    }

    /// Track allocation happens before suspending, so concurrent starts cannot share an ID.
    func add(_ filter: SCContentFilter) async {
        guard isEnabled, active, !isBusy else { return }
        guard let track = (1...254).map({ UInt8($0) }).first(where: { !reservedTracks.contains($0) && !trackIDs.contains($0) }) else {
            errorMessage = String(localized: "No free video input track is available.")
            return
        }
        errorMessage = nil
        let id = UUID()
        let operation = revision
        var registered = false
        do {
            let session = try makeSession(filter, frameRate)
            let capture = Capture(session)
            captures[id] = capture
            registered = true
            sharings.append(Sharing(id: id, track: track, title: Self.title(filter, track: track), state: .starting))
            session.didStop = { [weak self] error in
                Task { @MainActor in
                    guard let self, self.captures[id] != nil else { return }
                    self.errorMessage = error.localizedDescription
                    await self.stop(id: id)
                }
            }
            capture.consumer = Task { [weak self, weak capture, mixer] in
                for await event in session.frames {
                    guard let self, let capture, self.captures[id] === capture, !Task.isCancelled else { return }
                    switch event {
                    case .image(let frame):
                        capture.latestFrame = frame
                        await mixer.append(frame, track: track)
                    case .blank:
                        capture.latestFrame = nil
                        if let blank = Self.blackFrame() { await mixer.append(blank, track: track) }
                    }
                }
            }
            // SCK may stop producing complete frames for an unchanged window. A bounded
            // refresh lets newly installed/rebound scene objects receive that still image.
            capture.refresh = Task { [weak self, weak capture, mixer] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, let capture, self.captures[id] === capture else { return }
                    guard let frame = capture.latestFrame else { continue }
                    let now = CMClockGetTime(CMClockGetHostTimeClock())
                    guard now.seconds - frame.presentationTimeStamp.seconds >= 0.5,
                          let refresh = Self.retimed(frame, at: now) else { continue }
                    await mixer.append(refresh, track: track)
                }
            }
            try await capture.start.value
            guard operation == revision, captures[id] === capture, active else { return }
            if let index = sharings.firstIndex(where: { $0.id == id }) { sharings[index].state = .sharing }
        } catch {
            guard operation == revision, active, !registered || captures[id] != nil else { return }
            errorMessage = error.localizedDescription
            await stop(id: id)
        }
    }

    func change(id: UUID, filter: SCContentFilter) async {
        guard isEnabled, active, let capture = captures[id] else { return }
        let previous = capture.update
        let task = Task { [weak self] in
            await previous?.value
            guard let self, self.captures[id] === capture, !Task.isCancelled else { return }
            do {
                try await capture.start.value
                guard self.captures[id] === capture, !Task.isCancelled else { return }
                try await capture.session.update(filter)
                guard self.captures[id] === capture else { return }
                if let index = self.sharings.firstIndex(where: { $0.id == id }) {
                    self.sharings[index].title = Self.title(filter, track: self.sharings[index].track)
                }
            } catch { if self.captures[id] === capture { self.errorMessage = error.localizedDescription } }
        }
        capture.update = task
        await task.value
    }

    func stop(id: UUID) async {
        if let retirement = retiring[id] { await retirement.task.value; return }
        guard let capture = captures.removeValue(forKey: id), let row = sharings.first(where: { $0.id == id }) else { return }
        sharings.removeAll { $0.id == id }
        capture.consumer?.cancel()
        capture.update?.cancel()
        capture.refresh?.cancel()
        capture.session.didStop = nil
        if case .change(let pending) = selection, pending == id { selection = nil; pickerPresented = false }
        let operation = Task {
            // Finish pending startup before stopping. Track ownership lasts through cleanup.
            _ = await capture.start.result
            await capture.update?.value
            do { try await capture.session.stop() }
            catch { errorMessage = error.localizedDescription }
            await capture.consumer?.value
            await capture.refresh?.value
            capture.latestFrame = nil
            if let frame = Self.blackFrame() { await mixer.append(frame, track: row.track) }
        }
        retiring[id] = (row.track, operation)
        await operation.value
        retiring[id] = nil
    }

    func stop() async {
        if let stopping { await stopping.value; return }
        active = false
        revision += 1
        isBusy = true
        selection = nil
        pickerPresented = false
        if observing { SCContentSharingPicker.shared.remove(self); observing = false }
        if Self.pickerOwner === self { Self.pickerOwner = nil }
        SCContentSharingPicker.shared.isActive = Self.sources.contains { $0.value?.observing == true }
        let ids = Array(Set(captures.keys).union(retiring.keys))
        let operation = Task {
            let stops = ids.map { id in Task { await self.stop(id: id) } }
            for task in stops { await task.value }
            isBusy = false
        }
        stopping = operation
        await operation.value
        stopping = nil
    }

    func setFrameRate(_ value: Int) {
        guard (1...60).contains(value) else { return }
        frameRate = value
        for (id, capture) in captures {
            let previous = capture.update
            capture.update = Task { [weak self] in
                await previous?.value
                guard let self, self.captures[id] === capture, !Task.isCancelled else { return }
                do {
                    try await capture.start.value
                    guard self.captures[id] === capture, !Task.isCancelled else { return }
                    try await capture.session.setFrameRate(value)
                }
                catch { if self.captures[id] === capture { self.errorMessage = error.localizedDescription } }
            }
        }
    }

    private static func title(_ filter: SCContentFilter, track: UInt8) -> String {
        if #available(macOS 15.2, *) {
            if filter.style == .window, let window = filter.includedWindows.first {
                return window.title ?? window.owningApplication?.applicationName ?? String(localized: "Window")
            }
            if filter.style == .display, let display = filter.includedDisplays.first {
                return String(localized: "Display \(Int(display.displayID))")
            }
        }
        return String(localized: "Screen sharing · Track \(Int(track))")
    }

    nonisolated static func blackFrame() -> CMSampleBuffer? {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, 2, 2, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pixel) == kCVReturnSuccess, let pixel else { return nil }
        CVPixelBufferLockBaseAddress(pixel, [])
        if let base = CVPixelBufferGetBaseAddress(pixel) { memset(base, 0, CVPixelBufferGetDataSize(pixel)) }
        CVPixelBufferUnlockBaseAddress(pixel, [])
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel, formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    private static func retimed(_ frame: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: frame.duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: frame, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy) == noErr else { return nil }
        return copy
    }
}

extension ScreenCaptureSource: SCContentSharingPickerObserver {
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self, Self.pickerOwner === self else { return }
            self.selection = nil; self.pickerPresented = false
        }
    }
    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor [weak self] in
            guard let self, self.active, self.isEnabled else { return }
            if let stream {
                guard let id = self.captures.first(where: { $0.value.session.stream === stream })?.key else { return }
                if Self.pickerOwner === self { self.selection = nil; self.pickerPresented = false }
                await self.change(id: id, filter: filter)
            } else {
                guard Self.pickerOwner === self, case .add = self.selection else { return }
                self.selection = nil; self.pickerPresented = false
                await self.add(filter)
            }
        }
    }
    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor [weak self] in
            guard let self, Self.pickerOwner === self else { return }
            self.selection = nil; self.pickerPresented = false; self.errorMessage = error.localizedDescription
        }
    }
}

private final class ScreenCaptureOutput: NSObject, SCStreamOutput {
    let continuation: AsyncStream<ScreenSharingFrame>.Continuation
    init(continuation: AsyncStream<ScreenSharingFrame>.Continuation) { self.continuation = continuation }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int else { return }
        switch SCFrameStatus(rawValue: status) {
        case .complete: continuation.yield(.image(sampleBuffer))
        case .blank: continuation.yield(.blank)
        default: break
        }
    }
    deinit { continuation.finish() }
}

struct ScreenSourceControls: View {
    @ObservedObject var source: ScreenCaptureSource
    var addToScene: (UInt8) -> Void = { _ in }

    var body: some View {
        StudioSection(title: String(localized: "Video source"), subtitle: String(localized: "Share multiple screens and windows")) {
            Button { source.chooseContent() } label: {
                Label(String(localized: "Add screen or window…"), systemImage: "plus.rectangle.on.rectangle")
            }.disabled(source.isBusy || source.pickerPresented)
            ForEach(source.sharings) { sharing in
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: sharing.title).font(.callout.weight(.medium)).lineLimit(2)
                    Text(String(localized: "Track \(Int(sharing.track))")).font(.caption).foregroundStyle(.secondary)
                    if sharing.state == .starting { ProgressView(String(localized: "Starting sharing…")).controlSize(.small) }
                    HStack {
                        Button(String(localized: "Add to scene")) { addToScene(sharing.track) }.disabled(sharing.state != .sharing)
                        Button(String(localized: "Change…")) { source.chooseContent(id: sharing.id) }.disabled(source.pickerPresented || sharing.state != .sharing)
                        Button(String(localized: "Stop")) { Task { await source.stop(id: sharing.id) } }
                    }.disabled(source.isBusy)
                }.padding(.vertical, 4)
            }
            if source.isCapturing {
                Button(String(localized: "Stop all sharing")) { Task { await source.stop() } }.disabled(source.isBusy)
            }
            if source.isBusy { ProgressView(String(localized: "Stopping sharing…")).controlSize(.small) }
            if let error = source.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            Text(String(localized: "Each shared screen or window has its own video track. Add it to the scene to display it. Cameras stay connected; audio comes from the selected audio inputs."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
