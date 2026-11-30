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
        let stream = codec.outputStream
        let read = Task { var sizes: [Int] = []; for await sample in stream { sizes.append(sample.totalSampleSize) }; return sizes }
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
        #expect(await read.value == [10, 20, 40])

        let restartedStream = codec.outputStream
        let restartedRead = Task { var sizes: [Int] = []; for await sample in restartedStream { sizes.append(sample.totalSampleSize) }; return sizes }
        codec.startRunning()
        codec.append(try frame())
        outputs.emit(2, sample: try packet(bytes: 999))
        outputs.emit(3, sample: try packet(bytes: 50))
        #expect(codec.totalBytes == 50)
        #expect(codec.totalOutputBuffers == 1)
        #expect(codec.encodingStatistics?.generation != replaced.generation)
        codec.stopRunning()
        #expect(await restartedRead.value == [50])
    }

    @Test func concurrentOutputUsesOneAtomicCounterSnapshot() async throws {
        let outputs = VideoCodecTestOutputQueue()
        let factory = VideoCodecCounterTestFactory(identifier: UUID().uuidString, outputs: outputs)
        try await VideoCodecRegistry.shared.register(factory)
        let codec = VideoCodec()
        try codec.configure(.init(codec: VideoCodecCounterTestFactory.codec, codecFactoryIdentifier: factory.identifier))
        let stream = codec.outputStream
        let read = Task { var count = 0; for await _ in stream { count += 1 }; return count }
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
        #expect(await read.value == 100)
    }

    @Test func legacyVideoToolboxUsesTheSameOutputCounter() async throws {
        let codec = VideoCodec()
        try codec.configure(.init(videoSize: .init(width: 64, height: 48)))
        let stream = codec.outputStream
        codec.startRunning()
        defer { codec.stopRunning() }
        for index in 1...3 { codec.append(try frame(index: index, width: 64, height: 48)) }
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
        let statistics = try #require(codec.encodingStatistics)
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
        let stream = codec.outputStream
        let read = Task { var timestamps: [CMTime] = []; for await sample in stream { timestamps.append(sample.presentationTimeStamp) }; return timestamps }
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
        #expect(await read.value == [CMTime(value: 1, timescale: 30), CMTime(value: 2, timescale: 30)])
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
        #expect(CVPixelBufferGetWidth(image) == width)
        #expect(CVPixelBufferGetHeight(image) == height)
        CVPixelBufferLockBaseAddress(image, [])
        if let base = CVPixelBufferGetBaseAddress(image) { memset(base, 0, CVPixelBufferGetBytesPerRow(image) * CVPixelBufferGetHeight(image)) }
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

extension VideoCodecCounterTests {
    @Test func rewindAndSourceReplacementCancelOldDecoderCallbacks() async throws {
        let outputs = VideoCodecTestOutputQueue()
        let type = VideoCodecType(rawValue: 0x74544c31)
        try await VideoCodecRegistry.shared.register(VideoCodecDecoderTestFactory(identifier: UUID().uuidString, codec: type, outputs: outputs))
        let codec = VideoCodec()
        let stream = codec.outputStream
        let reader = Task { () -> [CMTime] in
            var times: [CMTime] = []
            for await sample in stream { times.append(sample.presentationTimeStamp) }
            return times
        }
        codec.startRunning()
        let epoch1 = VideoPlaybackTimeline.newSource(), epoch2 = VideoPlaybackTimeline.newSource()
        func input(_ time: Int64, epoch: Int64) throws -> CMSampleBuffer {
            let raw = try packet(bytes: 10, type: type)
            var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30),
                presentationTimeStamp: CMTime(value: time, timescale: 1), decodeTimeStamp: CMTime(value: time, timescale: 1))
            var result: CMSampleBuffer?
            try #require(CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: raw,
                sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &result) == noErr)
            let sample = try #require(result)
            VideoPlaybackTimeline.setSource(epoch, on: sample)
            return sample
        }
        codec.append(try input(600, epoch: epoch1))
        outputs.emit(0, sample: try frame(index: 1))
        codec.append(try input(10, epoch: epoch1)) // DTS rewind, even without an explicit status marker.
        outputs.emit(0, sample: try frame(index: 99))
        outputs.emit(1, sample: try frame(index: 2))
        codec.append(try input(1800, epoch: epoch2))
        outputs.emit(1, sample: try frame(index: 98))
        outputs.emit(2, sample: try frame(index: 3))
        codec.append(try input(601, epoch: epoch1)) // Old queued compressed input must be rejected too.
        outputs.emit(2, sample: try frame(index: 4))
        codec.stopRunning()
        #expect(await reader.value == (1...4).map { CMTime(value: Int64($0), timescale: 30) })
    }
}
