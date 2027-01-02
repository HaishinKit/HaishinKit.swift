import AVFoundation
import Testing
import VideoToolbox
@testable import HaishinKit

@Suite struct VideoToolboxCodecRecoveryTests {
    @Test(arguments: [false, true], [kVTVideoEncoderMalfunctionErr, kVTInvalidSessionErr, kVTParameterErr])
    func compressionSessionRecovery(registered: Bool, status: OSStatus) async throws {
        let failed = FailingVTSession(status: noErr)
        let replacement = FailingVTSession(status: noErr)
        var creations = 0
        let factory: VideoToolboxCodec.SessionFactory = { mode, _ in
            guard case .compression = mode else { throw VTSessionError.failedToCreate(status: kVTParameterErr) }
            creations += 1
            switch creations {
            case 1: return failed
            case 2: return replacement
            default: throw VTSessionError.failedToCreate(status: kVTParameterErr)
            }
        }
        let codec: VideoToolboxCodec
        if registered {
            codec = try VideoToolboxCodec(codec: .h264, operation: .encode, configuration: .init(), makeSession: factory)
        } else {
            codec = VideoToolboxCodec(makeSession: factory)
        }
        codec.startRunning()
        defer { codec.stopRunning() }

        let base = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 64, height: 64))
        // The failed submission must not advance the legacy frame interval.
        codec.frameInterval = 0.05
        let first = try retime(base, frame: 2)
        let second = try retime(base, frame: 4)
        let third = try retime(base, frame: 5)
        let (timestamps, continuation) = AsyncStream<CMTime>.makeStream()
        let output: VideoCodecOutputHandler = { continuation.yield($0.presentationTimeStamp) }
        defer { continuation.finish() }
        codec.setOutput(output)
        if registered {
            try codec.convert(first, output: output)
        } else {
            #expect(codec.append(first) == nil)
        }
        #expect(creations == 1)
        #expect(failed.conversionCount == 1)

        failed.conversionStatus = status
        if registered {
            do {
                try codec.convert(second, output: output)
                Issue.record("The failed native conversion must still throw")
            } catch let error as VTSessionError {
                guard case .failedToConvert(let actual) = error else { Issue.record("Unexpected error"); return }
                #expect(actual == status)
            }
        } else {
            #expect(codec.append(second) == (status == kVTParameterErr ? nil : status))
        }
        #expect(creations == 1)
        #expect(failed.conversionCount == 2)
        #expect(codec.isRunning)

        let recoverableSessionFailure = status == kVTVideoEncoderMalfunctionErr || status == kVTInvalidSessionErr
        #expect((codec.session == nil) == recoverableSessionFailure)
        #expect(failed.invalidated == recoverableSessionFailure)

        failed.conversionStatus = noErr
        if registered {
            try codec.convert(third, output: output)
        } else {
            #expect(codec.append(third) == nil)
        }

        #expect(creations == (recoverableSessionFailure ? 2 : 1))
        #expect(failed.invalidated == recoverableSessionFailure)
        #expect(failed.conversionCount == (recoverableSessionFailure ? 2 : 3))
        #expect(replacement.conversionCount == (recoverableSessionFailure ? 1 : 0))
        #expect(codec.isRunning)
        continuation.finish()
        var delivered: [CMTime] = []
        for await timestamp in timestamps { delivered.append(timestamp) }
        #expect(delivered == [first.presentationTimeStamp, third.presentationTimeStamp])
    }

    @Test func failedRecreationRetriesOnLaterInput() async throws {
        let failed = FailingVTSession(status: noErr)
        failed.conversionStatus = kVTVideoEncoderMalfunctionErr
        let replacement = FailingVTSession(status: noErr)
        var attempts = 0
        let codec = VideoToolboxCodec { _, _ in
            attempts += 1
            switch attempts {
            case 1: return failed
            case 2: throw VTSessionError.failedToCreate(status: kVTVideoEncoderNotAvailableNowErr)
            default: return replacement
            }
        }
        let stream = codec.outputStream
        codec.startRunning()
        defer { codec.stopRunning() }
        let base = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 64, height: 64))
        #expect(try codec.append(retime(base, frame: 1)) == kVTVideoEncoderMalfunctionErr)
        #expect(failed.invalidated)
        #expect(try codec.append(retime(base, frame: 2)) == nil)
        #expect(codec.session == nil)
        #expect(attempts == 2)
        let third = try retime(base, frame: 3)
        codec.append(third)
        #expect(attempts == 3)
        codec.stopRunning()
        var delivered: [CMTime] = []
        for await sample in stream { delivered.append(sample.presentationTimeStamp) }
        #expect(delivered == [third.presentationTimeStamp])
    }

    private func retime(_ source: CMSampleBuffer, frame: Int64) throws -> CMSampleBuffer {
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: CMTime(value: frame, timescale: 30),
            decodeTimeStamp: .invalid
        )
        var result: CMSampleBuffer?
        try #require(CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: source,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &result
        ) == noErr)
        return try #require(result)
    }
}
