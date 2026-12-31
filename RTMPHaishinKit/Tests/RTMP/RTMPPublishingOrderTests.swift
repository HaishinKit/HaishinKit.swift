@preconcurrency import AVFoundation
import Testing

@testable import HaishinKit
@testable import RTMPHaishinKit

@Suite struct RTMPPublishingOrderTests {
    @Test(arguments: [false, true])
    func closingWhilePreviewDrainsCancelsPublishing(fmle: Bool) async throws {
        let connection = RTMPConnection()
        defer { withExtendedLifetime(connection) {} }
        let stream = RTMPStream(connection: connection, fcPublishName: fmle ? "audio" : nil)
        // Hold the preview consumer without blocking the stream actor.
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        await stream.input.finish()
        stream.input.start { _ in for await _ in gate.stream {} }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1))
        pcm.frameLength = 1
        stream.mixer(MediaMixer(captureSessionMode: .manual), didOutput: pcm, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        let publishing = Task {
            try await stream.publish("audio") { _ in
                Issue.record("Cancelled publication generated metadata")
                return nil
            }
        }
        try await acknowledge(.publish, code: .publishStart, on: stream)
        await stream.closeFromConnection()
        gate.continuation.finish()
        guard case .failure(RTMPStream.Error.invalidState) = await publishing.result else {
            Issue.record("Publishing survived connection shutdown")
            return
        }
        #expect(await stream.readyState == .idle)
        let next = Task { try await stream.publish("next") }
        try await acknowledge(.publish, code: .publishStart, on: stream)
        _ = try await next.value
        #expect(await stream.readyState == .publishing)
        let closing = Task { try await stream.close() }
        try await acknowledge(.idle, code: .unpublishSuccess, on: stream)
        _ = try await closing.value
    }

    @Test func publishesEverySampleTimedAACPacketAcrossRestarts() async throws {
        let connection = RTMPConnection()
        defer { withExtendedLifetime(connection) {} }
        let stream = RTMPStream(connection: connection)
        let format = try #require(AudioSpecificConfig(bytes: [0x11, 0x90])?.makeAudioFormat())
        let sequence = try #require(RTMPAudioMessage(streamId: 0, timestamp: 0, formatDescription: format.formatDescription))

        for _ in 0..<2 {
            try await publishBurst(on: stream, format: format, sequenceSize: sequence.payload.count)
        }
    }

    @Test(arguments: [false, true])
    func closingDrainsAudioAndCodecOutputBeforeRestart(direct: Bool) async throws {
        let connection = RTMPConnection()
        defer { withExtendedLifetime(connection) {} }
        let stream = RTMPStream(connection: connection)
        let output = RTMPAudioPacketTestOutput()
        await stream.addOutput(output)
        let closeSize = RTMPCommandMessage(streamId: 0, transactionId: 0, objectEncoding: .amf0,
            commandName: "closeStream", commandObject: nil, arguments: []).payload.count
        for run in 1...2 {
            let publishing = Task { try await stream.publish("audio", metadata: { _ in nil }) }
            try await acknowledge(.publish, code: .publishStart, on: stream)
            _ = try await publishing.value
            let before = await stream.info.byteCount
            let closing = Task { try await submitAndClose(stream, direct: direct) }
            try await wait(for: .idle, on: stream)
            // The stream has submitted encoded packets before the close command.
            #expect(await stream.info.byteCount > before + closeSize)
            #expect(output.snapshot.count == 32 * run)
            if run == 1 {
                // Lose the first socket before the server acknowledges closeStream.
                await stream.closeFromConnection()
                guard case .failure(RTMPStream.Error.invalidState) = await closing.result else {
                    Issue.record("A disconnected close request must fail before its timeout")
                    return
                }
            } else {
                try await acknowledge(.idle, code: .unpublishSuccess, on: stream)
                try await closing.value
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func disconnectDuringClosePreventsFurtherPacketSubmission() async throws {
        let connection = RTMPConnection()
        defer { withExtendedLifetime(connection) {} }
        let stream = RTMPStream(connection: connection)
        let publishing = Task { try await stream.publish("audio", metadata: { _ in nil }) }
        try await acknowledge(.publish, code: .publishStart, on: stream)
        _ = try await publishing.value
        let before = await stream.info.byteCount
        await stream.input.finish()
        do {
            try await disconnectWhileDraining(stream)
            Issue.record("Closing a disconnected stream should fail")
        } catch RTMPStream.Error.invalidState {
            // The pending close was interrupted by connection teardown.
        }
        #expect(await stream.readyState == .idle)
        #expect(await stream.info.byteCount == before)
    }

    private func disconnectWhileDraining(_ stream: isolated RTMPStream) async throws {
        let format = try #require(AudioSpecificConfig(bytes: [0x11, 0x90])?.makeAudioFormat())
        let packet = AVAudioCompressedBuffer(format: format, packetCapacity: 1, maximumPacketSize: 16)
        memset(packet.data, 0, 16)
        packet.packetDescriptions?.pointee = .init(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: 16)
        packet.packetCount = 1
        packet.byteLength = 16
        // The receiver can run only after close() suspends to drain the queue.
        stream.input.startBatched(on: stream) { stream, sample in
            guard case .audio(let audio, let time) = sample else { return }
            await stream.closeFromConnection()
            stream.process(audio, when: time)
        }
        stream.append(packet, when: AVAudioTime(sampleTime: 0, atRate: format.sampleRate))
        _ = try await stream.close()
    }

    // Keep the actor busy so that close starts with the entire burst still queued.
    private func submitAndClose(_ stream: isolated RTMPStream, direct: Bool) async throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        pcm.frameLength = 1024
        let samples = try #require(pcm.floatChannelData?[0])
        memset(samples, 0, 1024 * MemoryLayout<Float>.size)
        for index in 0..<32 {
            let when = AVAudioTime(sampleTime: Int64(index * 1024), atRate: 48_000)
            if direct {
                stream.append(pcm, when: when)
            } else {
                stream.mixer(mixer, didOutput: pcm, when: when)
            }
        }
        _ = try await stream.close()
    }

    private func publishBurst(on stream: RTMPStream, format: AVAudioFormat, sequenceSize: Int) async throws {
        let publishing = Task { try await stream.publish("audio", metadata: { _ in nil }) }
        try await acknowledge(.publish, code: .publishStart, on: stream)
        _ = try await publishing.value
        let before = await stream.info.byteCount

        // RTMPTimestamp rejects a packet if a later sample time has already been published.
        var expected = sequenceSize
        for index in 0..<128 {
            let size = 16 + index % 32
            let packet = AVAudioCompressedBuffer(format: format, packetCapacity: 1, maximumPacketSize: size)
            memset(packet.data, Int32(index & 0xFF), size)
            packet.packetDescriptions?.pointee = .init(mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(size))
            packet.packetCount = 1
            packet.byteLength = UInt32(size)
            stream.append(packet, when: AVAudioTime(sampleTime: Int64(index * 1024), atRate: format.sampleRate))
            expected += RTMPAudioCodec.aac.headerSize + size
        }
        await stream.flushInput()
        let after = await stream.info.byteCount
        #expect(after - before == expected)

        let closing = Task { try await stream.close() }
        try await acknowledge(.idle, code: .unpublishSuccess, on: stream)
        _ = try await closing.value
    }

    private func wait(for state: StreamReadyState, on stream: RTMPStream) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await stream.readyState != state && ContinuousClock.now < deadline {
            await Task.yield()
        }
        try #require(await stream.readyState == state)
    }

    private func acknowledge(_ state: StreamReadyState, code: RTMPStream.Code, on stream: RTMPStream) async throws {
        try await wait(for: state, on: stream)
        let status = RTMPCommandMessage(streamId: 0, transactionId: 0, objectEncoding: .amf0,
            commandName: "onStatus", commandObject: nil, arguments: [["level": "status", "code": code.rawValue] as AMFObject])
        await stream.dispatch(status, type: .zero)
    }
}
