import CoreMedia

/// Serializes a native strategy and owns its output lifetime. Each make creates a new instance.
public actor VideoCodecSession {
    public let codecType: VideoCodecType
    public let operation: VideoCodecOperation
    public private(set) var configuration: VideoCodecConfiguration
    /// A single-consumer stream. Start consuming before input; buffered output is retained until consumed.
    public let outputStream: AsyncStream<CMSampleBuffer>
    private let output: AsyncStream<CMSampleBuffer>.Continuation
    private let factory: any VideoCodecFactory
    private var strategy: (any VideoCodec)?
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

    public func append(_ sampleBuffer: CMSampleBuffer) throws {
        guard !closed, let strategy else { throw VideoCodecError.invalidState }
        guard let description = sampleBuffer.formatDescription,
              CMFormatDescriptionGetMediaType(description) == kCMMediaType_Video else { throw VideoCodecError.invalidInput }
        if operation == .decode {
            guard sampleBuffer.imageBuffer == nil, CMFormatDescriptionGetMediaSubType(description) == codecType.rawValue else {
                throw VideoCodecError.invalidInput
            }
        } else if sampleBuffer.imageBuffer == nil { throw VideoCodecError.invalidInput }
        try strategy.convert(sampleBuffer, output: output)
    }

    public func update(_ configuration: VideoCodecConfiguration) throws {
        guard !closed, operation == .encode, let strategy else { throw VideoCodecError.invalidState }
        try strategy.update(configuration)
        self.configuration = configuration
    }

    /// Drains pending samples, releases the strategy, then closes output. Repeated calls are safe.
    public func finish() throws {
        guard !closed else { return }
        try strategy?.finish(output: output)
        invalidate()
    }

    /// Cancels without flushing. An already-created codec remains independent of its network session.
    public func invalidate() {
        guard !closed else { return }
        closed = true
        strategy?.invalidate()
        strategy = nil
        output.finish()
    }

    deinit { output.finish() }
}
