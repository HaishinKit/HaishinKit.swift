@preconcurrency import AVFoundation
import Testing
import VPXHaishinKit
@testable import HaishinKit
@testable import RTMPHaishinKit

@Suite struct RTMPPlaybackTimelineTests {
    @Test func backwardAndForwardSeeksAndReplacementPlayRebaseImmediately() async throws {
        try await RTMPVPXFactoryRegistration.ready.value
        let encoder = try VPXVideoEncoder(settings: .init(videoSize: .init(width: 64, height: 48), format: .vp9))
        defer { encoder.invalidate() }
        let sample = try pixelFrame()
        let packet = try #require(try encoder.encode(sample).first)
        let sequence = try #require(RTMPVideoMessage(streamId: 0, timestamp: 0, formatDescription: packet.formatDescription))
        let stream = RTMPStream(connection: RTMPConnection())
        let output = RTMPPresentationTestOutput()
        await stream.addOutput(output)
        try await play(stream, name: "first")
        await stream.dispatch(sequence, type: .zero)
        await stream.dispatch(try message(packet, milliseconds: 600_000), type: .zero)
        try await wait(output, count: 1)

        for (milliseconds, count) in [(UInt32(10_000), 2), (UInt32(1_800_000), 3)] {
            try await stream.seek(Double(milliseconds))
            await stream.dispatch(status("NetStream.Seek.Notify"), type: .zero)
            await stream.dispatch(try message(packet, milliseconds: milliseconds), type: .zero)
            try await wait(output, count: count)
        }
        try await play(stream, name: "replacement")
        await stream.dispatch(sequence, type: .zero)
        await stream.dispatch(try message(packet, milliseconds: 1000), type: .zero)
        try await wait(output, count: 4)
        #expect(output.times == [600, 10, 1800, 1].map { CMTime(value: Int64($0), timescale: 1) })

        let closing = Task { try await stream.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await stream.readyState != .idle, ContinuousClock.now < deadline { await Task.yield() }
        await stream.dispatch(status("NetStream.Play.Stop"), type: .zero)
        _ = try await closing.value
    }

    private func play(_ stream: RTMPStream, name: String) async throws {
        let playing = Task { try await stream.play(name) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await stream.readyState != .play, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await stream.readyState == .play)
        await stream.dispatch(status("NetStream.Play.Reset"), type: .zero)
        await stream.dispatch(status("NetStream.Play.Start"), type: .zero)
        _ = try await playing.value
    }
    private func wait(_ output: RTMPPresentationTestOutput, count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while output.times.count < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(output.times.count == count)
    }
    private func message(_ packet: CMSampleBuffer, milliseconds: UInt32) throws -> RTMPVideoMessage {
        try #require(RTMPVideoMessage(streamId: 0, timestamp: milliseconds, sampleBuffer: packet))
    }
    private func status(_ code: String) -> RTMPCommandMessage {
        RTMPCommandMessage(streamId: 0, transactionId: 0, objectEncoding: .amf0,
            commandName: "onStatus", commandObject: nil, arguments: [["level": "status", "code": code] as AMFObject])
    }
    private func pixelFrame() throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_420YpCbCr8Planar, nil, &pixel) == noErr)
        let image = try #require(pixel)
        CVPixelBufferLockBaseAddress(image, [])
        for plane in 0..<CVPixelBufferGetPlaneCount(image) {
            if let base = CVPixelBufferGetBaseAddressOfPlane(image, plane) {
                memset(base, plane == 0 ? 80 : 128, CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
            }
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        var format: CMFormatDescription?
        try #require(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &format) == noErr)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
            formatDescription: try #require(format), sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
