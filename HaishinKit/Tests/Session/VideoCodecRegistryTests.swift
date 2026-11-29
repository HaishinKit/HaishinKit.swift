import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import HaishinKit

@Suite struct VideoCodecRegistryTests {
    @Test func duplicateIdentifiersAreRejectedAndExplicitSelectionIsAvailable() async throws {
        let registry = VideoCodecRegistry()
        try await registry.register(TestCodecFactory(identifier: "one"))
        await #expect(throws: VideoCodecError.duplicateFactory("one")) { try await registry.register(TestCodecFactory(identifier: "one")) }
        try await registry.register(TestCodecFactory(identifier: "two"))
        let automatic = try await registry.make(.av1, operation: .encode)
        await automatic.invalidate()
        await #expect(throws: VideoCodecError.notRegistered) { _ = try await registry.make(.vp8, operation: .encode) }
        let selected = try await registry.make(.av1, operation: .encode, factoryIdentifier: "two")
        await selected.invalidate()
        #expect(await registry.factories.count == 2)
    }

    @Test func instancesOwnTheirStrategyAndDrainOutputBeforeClosing() async throws {
        let lifetime = CodecLifetime()
        let registry = VideoCodecRegistry()
        try await registry.register(TestCodecFactory(identifier: "test", lifetime: lifetime))
        let first = try await registry.make(.av1, operation: .encode)
        let second = try await registry.make(.av1, operation: .encode)
        #expect(lifetime.created == 2)
        let stream = await first.outputStream
        let read = Task { var samples: [CMSampleBuffer] = []; for await sample in stream { samples.append(sample) }; return samples }
        try await first.append(frame())
        var updated = VideoCodecConfiguration()
        updated.bitRate = 0
        await #expect(throws: VideoCodecError.invalidConfiguration) { try await first.update(updated) }
        #expect(await first.configuration.bitRate == 1_000_000)
        try await first.finish()
        try await first.finish()
        let samples = await read.value
        #expect(samples.count == 2) // Immediate output and a delayed sample drained by finish.
        await #expect(throws: VideoCodecError.invalidState) { try await first.append(frame()) }
        #expect(lifetime.invalidated == 1)
        try await second.append(frame()) // Finishing the first does not invalidate the second.
        await second.invalidate()
        #expect(lifetime.invalidated == 2)
    }

    @Test func videoToolboxStrategyDrainsAsynchronousOutput() async throws {
        let registry = VideoCodecRegistry()
        let encoder = try await registry.make(.h264, operation: .encode, configuration: .init(videoSize: .init(width: 64, height: 48)))
        let output = await encoder.outputStream
        let read = Task { var values: [CMSampleBuffer] = []; for await value in output { values.append(value) }; return values }
        for index in 0..<3 { try await encoder.append(frame(index: index, width: 64, height: 48)) }
        try await encoder.finish()
        let packets = await read.value
        #expect(packets.count == 3)
        let decoder = try await registry.make(.h264, operation: .decode)
        let decoded = await decoder.outputStream
        let frames = Task { var values: [CMSampleBuffer] = []; for await value in decoded { values.append(value) }; return values }
        for packet in packets { try await decoder.append(packet) }
        try await decoder.finish()
        let values = await frames.value
        #expect(values.count == 3)
        #expect(values.map(\.presentationTimeStamp).sorted { $0 < $1 } == packets.map(\.presentationTimeStamp).sorted { $0 < $1 })
        #expect(values.allSatisfy { $0.imageBuffer.map { CVPixelBufferGetWidth($0) == 64 && CVPixelBufferGetHeight($0) == 48 } == true })
    }

    private func frame(index: Int = 0, width: Int = 16, height: Int = 16) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        #expect(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixel) == noErr)
        let image = try #require(pixel)
        CVPixelBufferLockBaseAddress(image, [])
        if let base = CVPixelBufferGetBaseAddress(image) { memset(base, 0, CVPixelBufferGetBytesPerRow(image) * CVPixelBufferGetHeight(image)) }
        CVPixelBufferUnlockBaseAddress(image, [])
        var format: CMFormatDescription?
        #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format) == noErr)
        var timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 30), presentationTimeStamp: .init(value: Int64(index), timescale: 30), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: try #require(format), sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}

private final class CodecLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var ends = 0
    var created: Int { lock.withLock { count } }
    var invalidated: Int { lock.withLock { ends } }
    func create() { lock.withLock { count += 1 } }
    func end() { lock.withLock { ends += 1 } }
}
private struct TestCodecFactory: VideoCodecFactory {
    let identifier: String
    var lifetime = CodecLifetime()
    var capabilities: VideoCodecCapabilities { .init(encoding: [.av1], decoding: [.av1]) }
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws -> any VideoCodec {
        TestCodec(lifetime)
    }
}
private final class TestCodec: VideoCodec {
    private let lifetime: CodecLifetime
    private var pending: CMSampleBuffer?
    private var closed = false
    init(_ lifetime: CodecLifetime) { self.lifetime = lifetime; lifetime.create() }
    deinit { invalidate() }
    func convert(_ sample: CMSampleBuffer, output: AsyncStream<CMSampleBuffer>.Continuation) throws { pending = sample; output.yield(sample) }
    func update(_ configuration: VideoCodecConfiguration) throws {
        if configuration.bitRate <= 0 { throw VideoCodecError.invalidConfiguration }
    }
    func finish(output: AsyncStream<CMSampleBuffer>.Continuation) throws { if let pending { output.yield(pending) }; pending = nil }
    func invalidate() { if !closed { closed = true; pending = nil; lifetime.end() } }
}
