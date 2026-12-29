import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import HaishinKit

@Suite struct VideoCodecCounterTests {
    @Test func commonCountersRejectOldCallbacksAcrossReplacementAndRestart() async throws {
        let outputs = VideoCodecTestOutputQueue()
        let first = VideoCodecCounterTestFactory(identifier: UUID().uuidString, outputs: outputs)
        let second = VideoCodecCounterTestFactory(identifier: UUID().uuidString, outputs: outputs)
        try await VideoCodecRegistry.shared.register(first)
        try await VideoCodecRegistry.shared.register(second)
        let codec = VideoCodec()
        var settings = VideoCodecSettings(codec: VideoCodecCounterTestFactory.codec, codecFactoryIdentifier: first.identifier)
        try codec.configure(settings)
        #expect(codec.totalBytes == nil)
        let output = VideoCodecTestOutput()
        codec.delegate = output
        codec.startRunning()
        codec.append(try frame())
        #expect(codec.totalBytes == 0)
        outputs.emit(0, sample: try packet(bytes: 10))
        #expect(codec.totalBytes == 10)
        #expect(codec.totalOutputBuffers == 1)
        let original = try #require(codec.encodingStatistics)

        settings.bitRate += 1000
        try codec.configure(settings)
        codec.append(try frame())
        outputs.emit(1, sample: try packet(bytes: 20))
        #expect(codec.totalBytes == 30)
        #expect(codec.encodingStatistics?.generation == original.generation)

        settings.codecFactoryIdentifier = second.identifier
        try codec.configure(settings)
        #expect(codec.totalBytes == nil)
        codec.append(try frame())
        outputs.emit(0, sample: try packet(bytes: 999))
        outputs.emit(1, sample: try packet(bytes: 999))
        #expect(codec.totalBytes == 0)
        outputs.emit(2, sample: try packet(bytes: 40))
        let replaced = try #require(codec.encodingStatistics)
        #expect(replaced.totalBytes == 40)
        #expect(replaced.totalOutputBuffers == 1)
        #expect(replaced.generation != original.generation)
        codec.stopRunning()
        #expect(codec.totalBytes == nil)
        #expect(output.snapshot.map(\.totalSampleSize) == [10, 20, 40])

        codec.startRunning()
        try #require(codec.delegate === output)
        codec.append(try frame())
        outputs.emit(2, sample: try packet(bytes: 999))
        outputs.emit(3, sample: try packet(bytes: 50))
        #expect(codec.totalBytes == 50)
        #expect(codec.totalOutputBuffers == 1)
        #expect(codec.encodingStatistics?.generation != replaced.generation)
        codec.stopRunning()
        #expect(output.snapshot.map(\.totalSampleSize) == [10, 20, 40, 50])
    }

    @Test func replacingDelegateRejectsOldCallbacksAndDoesNotRetainReceiver() async throws {
        let outputs = VideoCodecTestOutputQueue()
        let factory = VideoCodecCounterTestFactory(identifier: UUID().uuidString, outputs: outputs)
        try await VideoCodecRegistry.shared.register(factory)
        let codec = VideoCodec()
        try codec.configure(.init(codec: VideoCodecCounterTestFactory.codec, codecFactoryIdentifier: factory.identifier))
        codec.startRunning()
        defer { codec.stopRunning() }
        let original = VideoCodecTestOutput()
        codec.delegate = original
        codec.append(try frame())
        var replacement: VideoCodecTestOutput? = VideoCodecTestOutput()
        codec.delegate = replacement
        codec.append(try frame(index: 1))
        outputs.emit(0, sample: try packet(bytes: 999))
        outputs.emit(1, sample: try packet(bytes: 10))
        #expect(original.snapshot.isEmpty)
        #expect(replacement?.snapshot.map(\.totalSampleSize) == [10])
        #expect(codec.totalBytes == 10)
        replacement = nil
        #expect(codec.delegate == nil)
        outputs.emit(1, sample: try packet(bytes: 999))
        #expect(codec.totalBytes == 10)
    }

    @Test(arguments: [true, false])
    func reentrantOutputIsSerializedAndCanBeInvalidated(invalidate: Bool) throws {
        let context = VideoCodecOutputContext()
        let outputs = VideoCodecTestOutputQueue()
        let second = try packet(bytes: 20)
        let third = try packet(bytes: 30)
        let output = VideoCodecTestOutput { receiver in
            #expect(context.snapshot?.totalBytes == 10)
            outputs.emit(0, sample: second)
            outputs.emit(0, sample: third)
            #expect(receiver.snapshot.count == 1)
            if invalidate { context.invalidate() }
        }
        outputs.append(context.makeHandler(generation: 1, operation: .encode, delegate: output))
        outputs.emit(0, sample: try packet(bytes: 10))
        #expect(output.snapshot.map(\.totalSampleSize) == (invalidate ? [10] : [10, 20, 30]))
    }

    @Test func replacementCannotOvertakeAnInFlightCallback() throws {
        let context = VideoCodecOutputContext()
        let replacement = VideoCodecTestOutput()
        let sample = try packet(bytes: 20)
        let original = VideoCodecTestOutput { _ in
            context.invalidate()
            let handler = context.makeHandler(generation: 2, operation: .encode, delegate: replacement)
            handler(sample)
            #expect(replacement.snapshot.isEmpty)
        }
        let handler = context.makeHandler(generation: 1, operation: .encode, delegate: original)
        handler(try packet(bytes: 10))
        handler(try packet(bytes: 999))
        #expect(original.snapshot.map(\.totalSampleSize) == [10])
        #expect(replacement.snapshot.map(\.totalSampleSize) == [20])
        #expect(context.snapshot?.totalBytes == 20)
    }

    @Test func concurrentOutputUsesOneAtomicCounterSnapshot() async throws {
        let outputs = VideoCodecTestOutputQueue()
        let factory = VideoCodecCounterTestFactory(identifier: UUID().uuidString, outputs: outputs)
        try await VideoCodecRegistry.shared.register(factory)
        let codec = VideoCodec()
        try codec.configure(.init(codec: VideoCodecCounterTestFactory.codec, codecFactoryIdentifier: factory.identifier))
        let output = VideoCodecTestOutput()
        codec.delegate = output
        codec.startRunning()
        codec.append(try frame())
        let sample = try packet(bytes: 10)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<100 { group.addTask { outputs.emit(0, sample: sample) } }
        }
        let statistics = try #require(codec.encodingStatistics)
        #expect(statistics.totalBytes == 1000)
        #expect(statistics.totalOutputBuffers == 100)
        codec.stopRunning()
        #expect(output.snapshot.count == 100)
    }

    @Test func legacyVideoToolboxUsesTheSameOutputCounter() async throws {
        let outgoing = OutgoingStream()
        try outgoing.setVideoSettings(.init(videoSize: .init(width: 64, height: 48)))
        let (stream, continuation) = AsyncStream<CMSampleBuffer>.makeStream()
        outgoing.startRunning { sample in
            if case .video(let buffer) = sample { continuation.yield(buffer) }
        }
        defer { outgoing.stopRunning() }
        for index in 1...3 { outgoing.append(try frame(index: index, width: 64, height: 48)) }
        let packets = try await withThrowingTaskGroup(of: [CMSampleBuffer].self) { group in
            group.addTask {
                var result: [CMSampleBuffer] = []
                for await sample in stream { result.append(sample); if result.count == 3 { break } }
                return result
            }
            group.addTask { try await Task.sleep(nanoseconds: 10_000_000_000); throw VideoCodecError.invalidState }
            defer { group.cancelAll() }
            return try await #require(group.next())
        }
        #expect(packets.count == 3)
        let statistics = try #require(outgoing.videoEncodingStatistics)
        #expect(statistics.totalBytes == packets.reduce(Int64(0)) { $0 + Int64($1.totalSampleSize) })
        #expect(statistics.totalOutputBuffers == 3)
    }

    @Test func invalidatedDecoderCannotEnqueueIntoItsReplacement() async throws {
        let outputs = VideoCodecTestOutputQueue()
        let firstType = VideoCodecType(rawValue: 0x74643131)
        let secondType = VideoCodecType(rawValue: 0x74643232)
        try await VideoCodecRegistry.shared.register(VideoCodecDecoderTestFactory(identifier: UUID().uuidString, codec: firstType, outputs: outputs))
        try await VideoCodecRegistry.shared.register(VideoCodecDecoderTestFactory(identifier: UUID().uuidString, codec: secondType, outputs: outputs))
        let codec = VideoCodec()
        let output = VideoCodecTestOutput()
        codec.delegate = output
        codec.startRunning()
        codec.append(try packet(bytes: 10, type: firstType))
        outputs.emit(0, sample: try frame(index: 1))
        codec.append(try packet(bytes: 10, type: secondType))
        outputs.emit(1, sample: try frame(index: 2))
        outputs.emit(0, sample: try frame(index: 99))
        #expect(codec.encodingStatistics == nil)
        #expect(codec.totalBytes == nil)
        #expect(codec.totalOutputBuffers == nil)
        codec.stopRunning()
        #expect(output.snapshot.map(\.presentationTimeStamp) == [CMTime(value: 1, timescale: 30), CMTime(value: 2, timescale: 30)])
    }

    @Test func normalIncomingSelectionPreservesBuiltinDecoderWhileExplicitRegistrySelectionRemainsAvailable() async throws {
        let registry = VideoCodecRegistry()
        let factory = VideoCodecDecoderTestFactory(identifier: "registered-h264", codec: .h264, outputs: VideoCodecTestOutputQueue())
        try await registry.register(factory)
        // H.264 always exercises the same built-in-priority branch without needing AV1 hardware.
        let ordinary = try registry.resolve(.h264, operation: .decode, preferBuiltin: true)
        #expect(ordinary.identifier == "videotoolbox")
        let explicit = try registry.resolve(.h264, operation: .decode, identifier: factory.identifier)
        #expect(explicit.identifier == factory.identifier)
        let lowLevel = try await registry.make(.h264, operation: .decode, factoryIdentifier: factory.identifier)
        await lowLevel.invalidate()
    }

    private func frame(index: Int = 0, width: Int = 16, height: Int = 16) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        #expect(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer) == noErr)
        let image = try #require(buffer)
        #expect(image.width == width)
        #expect(image.height == height)
        CVPixelBufferLockBaseAddress(image, [])
        if let base = image.baseAddress { memset(base, 0, image.bytesPerRow * image.height) }
        CVPixelBufferUnlockBaseAddress(image, [])
        var format: CMFormatDescription?
        #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format) == noErr)
        var timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 30), presentationTimeStamp: .init(value: Int64(index), timescale: 30), decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        #expect(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image, formatDescription: try #require(format), sampleTiming: &timing, sampleBufferOut: &result) == noErr)
        return try #require(result)
    }

    private func packet(bytes: Int, type: VideoCodecType = VideoCodecCounterTestFactory.codec) throws -> CMSampleBuffer {
        var format: CMFormatDescription?
        #expect(CMVideoFormatDescriptionCreate(allocator: nil, codecType: type.rawValue,
            width: 16, height: 16, extensions: nil, formatDescriptionOut: &format) == noErr)
        var block: CMBlockBuffer?
        #expect(CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block) == noErr)
        let blockBuffer = try #require(block)
        let payload = Data(repeating: 0xAA, count: bytes)
        #expect(payload.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: blockBuffer, offsetIntoDestination: 0, dataLength: bytes) } == noErr)
        var timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 30), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = bytes
        var result: CMSampleBuffer?
        #expect(CMSampleBufferCreateReady(allocator: nil, dataBuffer: blockBuffer, formatDescription: try #require(format), sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &result) == noErr)
        return try #require(result)
    }
}
