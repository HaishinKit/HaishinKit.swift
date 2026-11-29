import CoreMedia

/// Serializes a native strategy and owns its output lifetime. Each make creates a new instance.
public actor VideoCodecSession {
    /// The compressed bitstream format selected when the handle was created.
    public let codecType: VideoCodecType
    /// The conversion direction, fixed for this handle's lifetime.
    public let operation: VideoCodecOperation
    /// The last successfully accepted encoder controls, or the initial controls for a decoder.
    public private(set) var configuration: VideoCodecConfiguration
    /// Owned output samples for one consumer, retaining unconsumed samples in an unbounded buffer.
    /// Start consuming before input and coordinate input cadence; this sequence provides no network backpressure.
    public let outputStream: AsyncStream<CMSampleBuffer>
    private let output: AsyncStream<CMSampleBuffer>.Continuation
    private let factory: any VideoCodecFactory
    private var strategy: (any VideoCodecConvertible)?
    private var closed = false

    package init(factory: any VideoCodecFactory, codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) {
        self.factory = factory
        codecType = codec
        self.operation = operation
        self.configuration = configuration
        let stream = AsyncStream<CMSampleBuffer>.makeStream()
        outputStream = stream.stream
        output = stream.continuation
    }

    package func prepare() throws {
        guard !closed else { throw VideoCodecError.invalidState }
        if strategy == nil { strategy = try factory.make(codecType, operation: operation, configuration: configuration) }
    }

    /// Submits one image or compressed packet to the confined strategy.
    /// Conversion can emit zero or more samples asynchronously through `outputStream`.
    /// - Parameter sampleBuffer: A video image for encoding, or a packet with the selected subtype for decoding.
    /// - Throws: `VideoCodecError.invalidState` after closure, `VideoCodecError.invalidInput` for incompatible input,
    ///   or an implementation-specific pixel/timing/native conversion error.
    public func append(_ sampleBuffer: CMSampleBuffer) throws {
        guard !closed, let strategy else { throw VideoCodecError.invalidState }
        guard let description = sampleBuffer.formatDescription,
              CMFormatDescriptionGetMediaType(description) == kCMMediaType_Video else { throw VideoCodecError.invalidInput }
        if operation == .decode {
            guard sampleBuffer.imageBuffer == nil, CMFormatDescriptionGetMediaSubType(description) == codecType.rawValue else {
                throw VideoCodecError.invalidInput
            }
        } else if sampleBuffer.imageBuffer == nil { throw VideoCodecError.invalidInput }
        try strategy.convert(sampleBuffer) { [output] in output.yield($0) }
    }

    /// Replaces encoder controls only after the strategy accepts the update.
    /// - Parameter configuration: The complete new configuration. Native strategies may reject structural changes.
    /// - Throws: `VideoCodecError.invalidState` for decoders/closed handles, or an implementation-specific update error.
    public func update(_ configuration: VideoCodecConfiguration) throws {
        guard !closed, operation == .encode, let strategy else { throw VideoCodecError.invalidState }
        try strategy.update(configuration)
        self.configuration = configuration
    }

    /// Drains pending samples, releases the strategy, then closes `outputStream`.
    /// Repeated calls after successful completion are safe; subsequent input or updates throw.
    /// - Throws: A strategy-specific drain error. On failure the handle remains owned; retry or call `invalidate`.
    public func finish() throws {
        guard !closed else { return }
        try strategy?.finish { [output] in output.yield($0) }
        invalidate()
    }

    /// Cancels without draining, discards native pending work, and closes `outputStream`.
    /// Repeated calls are safe. Previously enqueued samples remain readable, but callbacks during teardown are rejected.
    /// This does not close a network session or remove the factory registration.
    public func invalidate() {
        guard !closed else { return }
        closed = true
        output.finish()
        strategy?.invalidate()
        strategy = nil
    }

    deinit { output.finish() }
}
