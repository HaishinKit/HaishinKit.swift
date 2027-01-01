import AVFoundation
import Testing
import VideoToolbox
@testable import HaishinKit

@Suite struct VideoToolboxCodecRecoveryTests {
    @Test(arguments: [false, true], [kVTVideoEncoderMalfunctionErr, kVTInvalidSessionErr, kVTParameterErr])
    func compressionSessionRecovery(registered: Bool, status: OSStatus) throws {
        let failed = FailingVTSession(status: noErr)
        let replacement = FailingVTSession(status: noErr)
        var creations = 0
        let factory: (VTSessionMode, VideoToolboxCodec) throws -> any VTSessionConvertible = { mode, _ in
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
        let first = try retime(base, frame: 1)
        let second = try retime(base, frame: 2)
        let third = try retime(base, frame: 3)
        let received = VideoCodecTestOutput()
        let output: VideoCodecOutputHandler = { received.videoCodec(didOutput: $0) }
        codec.setOutput(output)
        if registered {
            try codec.convert(first, output: output)
        } else {
            codec.append(first)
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
            codec.append(second)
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
            codec.append(third)
        }

        #expect(creations == (recoverableSessionFailure ? 2 : 1))
        #expect(failed.invalidated == recoverableSessionFailure)
        #expect(failed.conversionCount == (recoverableSessionFailure ? 2 : 3))
        #expect(replacement.conversionCount == (recoverableSessionFailure ? 1 : 0))
        #expect(codec.isRunning)
        #expect(received.snapshot.map(\.presentationTimeStamp) == [first.presentationTimeStamp, third.presentationTimeStamp])
    }

    @Test func failedRecreationRetriesOnLaterInput() throws {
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
        let received = VideoCodecTestOutput()
        codec.setOutput { received.videoCodec(didOutput: $0) }
        codec.startRunning()
        defer { codec.stopRunning() }
        let base = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 64, height: 64))
        codec.append(try retime(base, frame: 1))
        #expect(failed.invalidated)
        codec.append(try retime(base, frame: 2))
        #expect(codec.session == nil)
        #expect(attempts == 2)
        let third = try retime(base, frame: 3)
        codec.append(third)
        #expect(attempts == 3)
        #expect(received.snapshot.map(\.presentationTimeStamp) == [third.presentationTimeStamp])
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
