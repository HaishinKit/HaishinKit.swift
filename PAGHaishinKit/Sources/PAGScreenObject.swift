import CoreGraphics
import CoreImage
import Foundation
import HaishinKit
import PAG

private enum PAGSampleError: LocalizedError {
    case invalidFile, invalidFrame, fileTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidFile: "The selected file is not a supported PAG animation."
        case .invalidFrame: "Could not decode this PAG frame."
        case .fileTooLarge: "The PAG file exceeds the 16 MiB sample limit."
        }
    }
}

// The pointer belongs to one PAGDecoder actor; nobody can call the native decoder concurrently.
private final class NativePAGHandle: @unchecked Sendable {
    let value: OpaquePointer
    init(_ value: OpaquePointer) { self.value = value }
    deinit { pag_release(UnsafeRawPointer(value)) }
}

// Shared with the opt-in short-document regression test; caller owns the returned decoder.
func makePAGDecoder(_ file: OpaquePointer, maxFrameRate: Float = 12) throws -> OpaquePointer {
    let sourceWidth = Int(pag_composition_get_width(file))
    let sourceHeight = Int(pag_composition_get_height(file))
    let largest = max(sourceWidth, sourceHeight)
    let sourceRate = pag_layer_get_frame_rate(file)
    guard sourceWidth > 0, sourceHeight > 0, largest <= 4096, sourceRate.isFinite, sourceRate > 0, maxFrameRate.isFinite, maxFrameRate > 0,
        maxFrameRate <= 12,
        var pointer = pag_decoder_create(file, maxFrameRate, largest > 320 ? 320 / Float(largest) : 1)
    else {
        throw PAGSampleError.invalidFile
    }
    // Short documents may round to zero frames at the preview rate. Decode at the source
    // rate in that case; playback still schedules no more than twelve updates per second.
    if pag_decoder_get_num_frames(pointer) == 0 {
        pag_release(UnsafeRawPointer(pointer))
        guard sourceRate.isFinite, sourceRate > 0,
            let fallback = pag_decoder_create(file, sourceRate, largest > 320 ? 320 / Float(largest) : 1)
        else {
            throw PAGSampleError.invalidFile
        }
        pointer = fallback
    }
    return pointer
}

actor PAGDecoder {
    nonisolated let width: Int
    nonisolated let height: Int
    nonisolated let frameCount: Int
    nonisolated let framesPerSecond: Double
    private var handle: NativePAGHandle?

    init(data: Data, maxFrameRate: Float = 12) throws {
        guard !data.isEmpty else { throw PAGSampleError.invalidFile }
        guard data.count <= 16 * 1024 * 1024 else { throw PAGSampleError.fileTooLarge }
        let activity = PAGApplicationActivity.shared
        let initialActivity = activity.snapshot()
        try activity.checkActive(since: initialActivity)
        guard let file = data.withUnsafeBytes({ pag_file_load($0.baseAddress, $0.count, "") }) else { throw PAGSampleError.invalidFile }
        defer { pag_release(UnsafeRawPointer(file)) }
        try activity.checkActive(since: initialActivity)
        let pointer = try makePAGDecoder(file, maxFrameRate: maxFrameRate)
        let owner = NativePAGHandle(pointer)
        let width = Int(pag_decoder_get_width(pointer))
        let height = Int(pag_decoder_get_height(pointer))
        let count = Int(pag_decoder_get_num_frames(pointer))
        let fps = Double(pag_decoder_get_frame_rate(pointer))
        guard (1...320).contains(width), (1...320).contains(height), count > 0, fps.isFinite, fps > 0 else {
            throw PAGSampleError.invalidFile
        }
        try activity.checkActive(since: initialActivity)
        self.handle = owner
        self.width = width
        self.height = height
        self.frameCount = count
        self.framesPerSecond = fps
    }

    func close() { handle = nil }

    func frame(_ index: Int) throws -> CGImage {
        try PAGApplicationActivity.shared.checkActive()
        guard let handle, index >= 0, index < frameCount else { throw PAGSampleError.invalidFrame }
        let row = width * 4
        var data = Data(count: row * height)
        let success = data.withUnsafeMutableBytes {
            pag_decoder_read_frame(handle.value, Int32(index), $0.baseAddress, row, pag_color_type_bgra_8888, pag_alpha_type_premultiplied)
        }
        guard success, let provider = CGDataProvider(data: data as CFData),
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                space: colorSpace,
                bitmapInfo: [.byteOrder32Little, .init(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        else { throw PAGSampleError.invalidFrame }
        return image
    }
}

/// A looping, silent PAG layer for MediaMixer's SDR offscreen composition.
///
/// Decoder work is serialized away from ScreenActor. Input is limited to 16 MiB and source
/// dimensions to 4096 pixels; decoded output is capped at 320 pixels and 12 updates/second.
/// Construct, edit and control this object on ScreenActor. Call `close()` before discarding it.
/// Only iOS and macOS are supported. Internal PAG text/image editing and scene persistence
/// are outside this module. No PAGView or GPU texture sharing is required.
/// On iOS, load while the application is active. Inactive transitions cancel loading and
/// suspend new frame reads; transient background failures do not permanently close playback.
/// iOS application extensions are unsupported.
/// Pause hidden views explicitly and resume on return. Native work already in flight uses
/// libpag/tgfx's own background GPU gate; this module does not promise instantaneous shutdown.
@available(iOSApplicationExtension, unavailable, message: "PAG requires the foreground application lifecycle.")
public final class PAGScreenObject: ScreenObject {
    /// The snapshot discriminator; the default scene factory cannot restore PAG layers.
    public override class var type: String { "pag" }

    private let decoder: PAGDecoder
    private let onError: @Sendable (any Error) -> Void
    private var task: Task<Void, Never>?
    private var image: CIImage?
    private var epoch = 0
    private var isClosed = false
    private var displayedFrame = 0

    /// Loads and decodes a PAG document before exposing the layer.
    /// - Parameters:
    ///   - data: Complete PAG file bytes, at most 16 MiB. The decoder retains its own document.
    ///   - id: Optional screen object identifier.
    ///   - onError: Playback failures, invoked on ScreenActor. The callback must return promptly.
    /// - Throws: Invalid, oversized or unsupported documents, or first-frame decoding failures.
    /// Loading is asynchronous; cancellation or iOS inactivity discards the new layer without
    /// modifying a screen. Inactive loading throws `CancellationError`; retry while active.
    public convenience init(data: Data, id: String? = nil, onError: @escaping @Sendable (any Error) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        let activity = PAGApplicationActivity.shared
        #if os(iOS)
            await activity.prepare()
        #endif
        let initialActivity = activity.snapshot()
        try activity.checkActive(since: initialActivity)
        let decoder: PAGDecoder
        do {
            decoder = try await Task.detached { try PAGDecoder(data: data) }.value
        } catch {
            try Task.checkCancellation()
            try activity.checkActive(since: initialActivity)
            throw error
        }
        let firstFrame: CGImage
        do {
            firstFrame = try await decoder.frame(0)
            try Task.checkCancellation()
            try activity.checkActive(since: initialActivity)
        } catch {
            await decoder.close()
            try Task.checkCancellation()
            try activity.checkActive(since: initialActivity)
            throw error
        }
        self.init(decoder: decoder, firstFrame: firstFrame, id: id, onError: onError)
    }

    // The lower-rate decoder seam lets tests exercise real low-fps frames without shipping assets.
    init(decoder: PAGDecoder, firstFrame: CGImage, id: String? = nil, onError: @escaping @Sendable (any Error) -> Void = { _ in }) {
        self.decoder = decoder
        self.image = CIImage(cgImage: firstFrame)
        self.onError = onError
        super.init(id: id)
        size = CGSize(width: decoder.width, height: decoder.height)
        horizontalAlignment = .left
        verticalAlignment = .top
    }

    /// Starts or resumes looping playback. Repeated calls do nothing; resuming restarts the clock.
    public func play() {
        guard !isClosed else { return }
        guard task == nil else { return }
        let decoder = decoder
        let currentEpoch = epoch
        let previouslyDisplayedFrame = displayedFrame
        let activity = PAGApplicationActivity.shared
        task = Task { @ScreenActor [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            var previous = previouslyDisplayedFrame
            while !Task.isCancelled && self != nil {
                var requestedActivity: PAGApplicationActivity.Snapshot?
                do {
                    try await clock.sleep(for: .milliseconds(84))
                    let currentActivity = activity.snapshot()
                    guard currentActivity.isActive else { continue }
                    requestedActivity = currentActivity
                    let elapsed = start.duration(to: clock.now).components
                    let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                    let frame = Int((seconds * decoder.framesPerSecond).truncatingRemainder(dividingBy: Double(decoder.frameCount)))
                    guard frame != previous else { continue }
                    let next = try await decoder.frame(frame)
                    guard let self, self.epoch == currentEpoch, !Task.isCancelled else { return }
                    guard activity.snapshot() == currentActivity else { continue }
                    self.image = CIImage(cgImage: next)
                    self.displayedFrame = frame
                    self.invalidateLayout()
                    previous = frame
                } catch is CancellationError {
                    if Task.isCancelled { return }
                    // Inactivity is temporary; retain the decoder and retry on return.
                    continue
                } catch {
                    if let requestedActivity, activity.snapshot() != requestedActivity { continue }
                    if let self, self.epoch == currentEpoch {
                        self.isClosed = true
                        self.task = nil
                        self.onError(error)
                        await decoder.close()
                    }
                    return
                }
            }
        }
    }

    /// Stops frame updates without releasing the document. Call `play()` to resume.
    public func pause() {
        epoch += 1
        task?.cancel()
        task = nil
    }

    /// Cancels playback and releases the native decoder. Idempotent; a closed layer cannot resume.
    public func close() async {
        isClosed = true
        epoch += 1
        let pending = task
        task = nil
        pending?.cancel()
        await pending?.value
        await decoder.close()
    }

    /// Produces the current premultiplied image, scaled and cropped to the visible layer bounds.
    /// - Parameter renderer: The compositor providing visible bounds, in screen pixels.
    /// - Returns: The current frame, or an empty image when the layer is outside the output.
    public override func makeImage(_ renderer: some ScreenRenderer) -> CIImage? {
        let visible = bounds.intersection(renderer.bounds)
        guard !bounds.isEmpty, !visible.isEmpty, let image else { return CIImage() }
        return
            image
            .transformed(by: .init(scaleX: bounds.width / image.extent.width, y: bounds.height / image.extent.height))
            .cropped(
                to: CGRect(
                    x: visible.minX - bounds.minX, y: bounds.maxY - visible.maxY,
                    width: visible.width, height: visible.height
                ))
    }
}
