@preconcurrency import AVFoundation
import Testing
@testable import HaishinKit
@testable import RTMPHaishinKit

@Suite struct RTMPAudioPacketOwnershipTests {
    private final class EncoderOutput: AudioCodecDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var messages: [RTMPAudioMessage] = []

        var snapshot: [RTMPAudioMessage] { lock.withLock { messages } }

        func audioCodec(didOutput buffer: AVAudioBuffer, when: AVAudioTime) {
            guard let buffer = buffer as? AVAudioCompressedBuffer,
                  let message = RTMPAudioMessage(streamId: 0, timestamp: 21, audioBuffer: buffer) else { return }
            lock.withLock { messages.append(message) }
        }
    }

    @Test func queuedAudioPacketsDecodeLikeSequentialDelivery() async throws {
        let encoded = try encodeAudio()
        let format = try #require(encoded.0)
        let messages = encoded.1
        try #require(messages.count > 8)
        let header = try #require(RTMPAudioMessage(streamId: 0, timestamp: 0, formatDescription: format))
        let serial = RTMPStream(connection: RTMPConnection())
        let batch = RTMPStream(connection: RTMPConnection())
        let serialOutput = RTMPAudioPacketTestOutput()
        let batchOutput = RTMPAudioPacketTestOutput()
        try await start(serial, output: serialOutput)
        try await start(batch, output: batchOutput)
        // Invalid short audio must not access the packet-type byte or create
        // an empty compressed buffer before the valid sequence header arrives.
        for payload in [Data([0xaf]), Data([0xaf, 1])] {
            let malformed = RTMPChunkMessageHeader()
            malformed.messageLength = payload.count
            let bytes = RTMPChunkBuffer()
            bytes.put(payload)
            try malformed.put(bytes, chunkSize: payload.count)
            await batch.dispatch(RTMPAudioMessage(malformed), type: .one)
        }
        await serial.dispatch(header, type: .zero)
        await batch.dispatch(header, type: .zero)
        for (index, message) in messages.enumerated() {
            await serial.dispatch(message, type: .one)
            try await wait(serialOutput, count: index + 1)
        }
        // Submit without waiting for decoded output between packets.
        for message in messages { await batch.dispatch(message, type: .one) }
        try await wait(batchOutput, count: serialOutput.snapshot.count)
        #expect(batchOutput.snapshot == serialOutput.snapshot)
        try await stop(serial)
        try await stop(batch)
    }

    private func encodeAudio() throws -> (CMFormatDescription?, [RTMPAudioMessage]) {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let encoder = AudioCodec()
        encoder.settings = AudioCodecSettings(bitRate: 128_000, sampleRate: 48_000, format: .aac)
        let output = EncoderOutput()
        encoder.delegate = output
        encoder.startRunning()
        for frame in 0..<32 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
            buffer.frameLength = 1024
            let channels = try #require(buffer.floatChannelData)
            for index in 0..<1024 {
                let time = Double(frame * 1024 + index) / 48_000
                channels[0][index] = Float(sin(2 * .pi * 440 * time) * 0.08)
                channels[1][index] = Float(sin(2 * .pi * 880 * time) * 0.08)
            }
            encoder.append(buffer, when: AVAudioTime(sampleTime: Int64(frame * 1024), atRate: 48_000))
        }
        let description = encoder.outputFormat?.formatDescription
        encoder.stopRunning()
        return (description, output.snapshot)
    }

    private func start(_ stream: RTMPStream, output: RTMPAudioPacketTestOutput) async throws {
        await stream.addOutput(output)
        let playing = Task { try await stream.play("audio") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await stream.readyState != .play, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await stream.readyState == .play)
        await stream.dispatch(status("NetStream.Play.Start"), type: .zero)
        _ = try await playing.value
    }

    @Test func connectionCloseInterruptsPendingPlaybackBeforeRestart() async throws {
        let connection = RTMPConnection(requestTimeout: 2000)
        defer { withExtendedLifetime(connection) {} }
        let stream = RTMPStream(connection: connection)
        let first = Task { try await stream.play("first") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await stream.readyState != .play, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await stream.readyState == .play)
        await stream.closeFromConnection()
        try #require(await stream.readyState == .idle)
        #expect(await !stream.incoming.isRunning)
        try await start(stream, output: RTMPAudioPacketTestOutput())
        guard case .failure(RTMPStream.Error.invalidState) = await first.result else {
            Issue.record("A disconnected play request must fail before its timeout")
            return
        }
        #expect(await stream.readyState == .playing)
        #expect(await stream.incoming.isRunning)
        try await stop(stream)
    }

    @Test func pauseAndResumeMatchTheRequestedState() async throws {
        let connection = RTMPConnection(requestTimeout: 1000)
        defer { withExtendedLifetime(connection) {} }
        let stream = RTMPStream(connection: connection)
        try await start(stream, output: RTMPAudioPacketTestOutput())
        for code in [RTMPStream.Code.pauseNotify, .unpauseNotify] {
            let request = try await pendingToggle(on: stream)
            await stream.dispatch(status(code.rawValue), type: .zero)
            _ = try await request.value
        }
        try await stop(stream)
    }

    @Test func closeInterruptsPendingPauseAndAllowsNewPlayback() async throws {
        let connection = RTMPConnection(requestTimeout: 1000)
        defer { withExtendedLifetime(connection) {} }
        let stream = RTMPStream(connection: connection)
        try await start(stream, output: RTMPAudioPacketTestOutput())
        let pending = try await pendingToggle(on: stream)
        let closing = Task { try await stream.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await stream.readyState != .idle, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await stream.readyState == .idle)
        await stream.dispatch(status("NetStream.Pause.Notify"), type: .zero)
        await stream.dispatch(status("NetStream.Play.Stop"), type: .zero)
        _ = try await closing.value
        guard case .failure(RTMPStream.Error.invalidState) = await pending.result else {
            Issue.record("A superseded pause request should be rejected immediately")
            return
        }
        #expect(await !stream.incoming.isRunning)
        try await start(stream, output: RTMPAudioPacketTestOutput())
        #expect(await stream.incoming.isRunning)
        try await stop(stream)
    }

    private func pendingToggle(on stream: RTMPStream) async throws -> Task<RTMPResponse, any Error> {
        let before = await stream.info.byteCount
        let request = Task { try await stream.togglePause() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await stream.info.byteCount == before, ContinuousClock.now < deadline { await Task.yield() }
        try #require(await stream.info.byteCount > before)
        return request
    }

    private func stop(_ stream: RTMPStream) async throws {
        let closing = Task { try await stream.close() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await stream.readyState != .idle, ContinuousClock.now < deadline { await Task.yield() }
        await stream.dispatch(status("NetStream.Play.Stop"), type: .zero)
        _ = try await closing.value
    }
    private func status(_ code: String) -> RTMPCommandMessage {
        RTMPCommandMessage(streamId: 0, transactionId: 0, objectEncoding: .amf0, commandName: "onStatus",
            commandObject: nil, arguments: [["level": "status", "code": code] as AMFObject])
    }
    private func wait(_ output: RTMPAudioPacketTestOutput, count: Int) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while output.snapshot.count < count, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        try #require(output.snapshot.count >= count)
    }
}
