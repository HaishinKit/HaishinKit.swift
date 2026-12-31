#if os(iOS) || os(tvOS) || os(macOS)

import AVFoundation
import MetalKit

/// Displays video from a mixer or stream using Metal.
///
/// When the main actor is busy, only the latest waiting image is kept.
public class MTHKView: MTKView {
    /// Specifies how the video is displayed within a player layer’s bounds.
    public var videoGravity: AVLayerVideoGravity = .resizeAspect
    /// The explicitly selected display range. HDR expects BT.2100 HLG video.
    public private(set) var dynamicRangeMode: DynamicRangeMode = .sdr

    private nonisolated let trackSelection = MixerTrackSelection(audioTrackId: nil)
    private nonisolated let frames = MediaQueue<CMSampleBuffer>.preview()
    private var displayImage: CIImage?
    private var outputColorSpace: CGColorSpace?
    private var restoreSDRConfiguration: (@MainActor () -> Void)?
    private lazy var commandQueue: (any MTLCommandQueue)? = {
        return device?.makeCommandQueue()
    }()
    private var context: CIContext?
    private var effects: [any VideoEffect] = .init()

    /// Initializes and returns a newly allocated view object with the specified frame rectangle.
    public init(frame: CGRect) {
        super.init(frame: frame, device: MTLCreateSystemDefaultDevice())
        configurePreview()
    }

    /// Returns an object initialized from data in a given unarchiver.
    public required init(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        self.device = MTLCreateSystemDefaultDevice()
        configurePreview()
    }

    private func configurePreview() {
        framebufferOnly = false
        enableSetNeedsDisplay = true
        if let device {
            context = CIContext(mtlDevice: device, options: [.cacheIntermediates: false, .name: "MTHKView", .workingFormat: CIFormat.RGBAh.rawValue])
        }
        frames.startIsolated { [weak self] sampleBuffer in
            guard let self else { return }
            self.displayImage = try? sampleBuffer.imageBuffer?.makeCIImage()
            #if os(macOS)
            self.needsDisplay = true
            #else
            self.setNeedsDisplay()
            #endif
        }
    }

    /// Redraws the view’s contents.
    override public func draw(_ rect: CGRect) {
        guard
            let context,
            let currentDrawable = currentDrawable,
            let commandBuffer = commandQueue?.makeCommandBuffer() else {
            return
        }
        if
            let currentRenderPassDescriptor = currentRenderPassDescriptor,
            let renderCommandEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: currentRenderPassDescriptor) {
            renderCommandEncoder.endEncoding()
        }
        guard let displayImage else {
            commandBuffer.present(currentDrawable)
            commandBuffer.commit()
            return
        }

        var scaleX: CGFloat = 0
        var scaleY: CGFloat = 0
        var translationX: CGFloat = 0
        var translationY: CGFloat = 0
        switch videoGravity {
        case .resize:
            scaleX = drawableSize.width / displayImage.extent.width
            scaleY = drawableSize.height / displayImage.extent.height
        case .resizeAspect:
            let scale: CGFloat = min(drawableSize.width / displayImage.extent.width, drawableSize.height / displayImage.extent.height)
            scaleX = scale
            scaleY = scale
            translationX = (drawableSize.width - displayImage.extent.width * scale) / scaleX / 2
            translationY = (drawableSize.height - displayImage.extent.height * scale) / scaleY / 2
        case .resizeAspectFill:
            let scale: CGFloat = max(drawableSize.width / displayImage.extent.width, drawableSize.height / displayImage.extent.height)
            scaleX = scale
            scaleY = scale
            translationX = (drawableSize.width - displayImage.extent.width * scale) / scaleX / 2
            translationY = (drawableSize.height - displayImage.extent.height * scale) / scaleY / 2
        default:
            break
        }

        var scaledImage: CIImage = displayImage
        for effect in effects {
            scaledImage = effect.execute(scaledImage)
        }

        scaledImage = scaledImage
            .transformed(by: CGAffineTransform(translationX: translationX, y: translationY))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let destination = CIRenderDestination(
            width: Int(drawableSize.width),
            height: Int(drawableSize.height),
            pixelFormat: colorPixelFormat,
            commandBuffer: commandBuffer,
            mtlTextureProvider: { () -> (any MTLTexture) in
                return currentDrawable.texture
            })

        _ = try? startRendering(scaledImage, to: destination, using: context)

        commandBuffer.present(currentDrawable)
        commandBuffer.commit()
    }

    func startRendering(_ image: CIImage, to destination: CIRenderDestination, using context: CIContext) throws -> CIRenderTask {
        if let outputColorSpace {
            destination.colorSpace = outputColorSpace
        }
        return try context.startTask(toRender: image, to: destination)
    }

    /// Registers a video effect.
    public func registerVideoEffect(_ effect: some VideoEffect) -> Bool {
        if effects.contains(where: { $0 === effect }) {
            return false
        }
        effects.append(effect)
        return true
    }

    /// Unregisters a video effect.
    public func unregisterVideoEffect(_ effect: some VideoEffect) -> Bool {
        if let index = effects.firstIndex(where: { $0 === effect }) {
            effects.remove(at: index)
            return true
        }
        return false
    }

    /// Sets the display range to match the mixer or the expected incoming video.
    ///
    /// Call this explicitly; incoming sample buffers do not change the selected mode.
    /// HDR display requires iOS 16 or later or macOS. On tvOS, use `PiPHKView`.
    public func setDynamicRangeMode(_ dynamicRangeMode: DynamicRangeMode) {
        guard self.dynamicRangeMode != dynamicRangeMode else {
            return
        }
        self.dynamicRangeMode = dynamicRangeMode
        #if !os(tvOS)
        if #available(iOS 16.0, macOS 12.0, *) {
            let metalLayer = layer as? CAMetalLayer
            switch dynamicRangeMode {
            case .hdr:
                if restoreSDRConfiguration == nil {
                    let pixelFormat = colorPixelFormat
                    let colorSpace = metalLayer?.colorspace
                    let wantsEDR = metalLayer?.wantsExtendedDynamicRangeContent ?? false
                    let metadata = metalLayer?.edrMetadata
                    restoreSDRConfiguration = { [weak self, weak metalLayer] in
                        self?.colorPixelFormat = pixelFormat
                        metalLayer?.colorspace = colorSpace
                        metalLayer?.wantsExtendedDynamicRangeContent = wantsEDR
                        metalLayer?.edrMetadata = metadata
                    }
                }
                colorPixelFormat = .rgba16Float
                // Floating-point EDR drawables carry display-linear values, including HDR highlights above 1.
                outputColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
                metalLayer?.colorspace = outputColorSpace
                metalLayer?.wantsExtendedDynamicRangeContent = true
                metalLayer?.edrMetadata = nil
            case .sdr:
                restoreSDRConfiguration?()
                restoreSDRConfiguration = nil
                outputColorSpace = nil
            }
        }
        #endif
    }
}

extension MTHKView: MediaMixerOutput {
    // MARK: MediaMixerOutput
    /// The source track, `UInt8.max` for mixed video (the default), or `nil` to disable video.
    /// The mixer reads the selection synchronously before each delivery.
    nonisolated public var videoTrackId: UInt8? {
        get { trackSelection.videoTrackId }
        set { trackSelection.selectTrack(newValue, mediaType: .video) }
    }

    /// The mixer audio selection. Defaults to `nil`. The view ignores delivered audio.
    nonisolated public var audioTrackId: UInt8? {
        get { trackSelection.audioTrackId }
        set { trackSelection.selectTrack(newValue, mediaType: .audio) }
    }

    /// Selects the mixer video to display.
    /// - Parameters:
    ///   - id: A source track, `UInt8.max` for mixed video, or `nil` to disable video.
    ///   - mediaType: Only `.video` changes the selection.
    public func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) async {
        if mediaType == .video {
            videoTrackId = id
        }
    }

    /// Ignores audio from the mixer.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
    }

    /// Queues a read-only mixer sample for display on the main actor.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        frames.append(sampleBuffer)
    }
}

extension MTHKView: StreamOutput {
    // MARK: StreamOutput
    /// Ignores audio from the stream.
    nonisolated public func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
    }

    /// Queues a read-only stream sample for display on the main actor.
    nonisolated public func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
        frames.append(video)
    }
}

#endif
