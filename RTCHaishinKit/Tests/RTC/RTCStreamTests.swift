import AVFoundation
import Testing
import VPXHaishinKit
@testable import HaishinKit
@testable import RTCHaishinKit

@Suite struct RTCStreamTests {
    @Test func negotiationAndSendingKeepTheCodecUntilClose() async throws {
        let factory = RTCVPXTestFactory()
        try await VideoCodecRegistry.shared.register(factory)
        for negotiate in [true, false] {
            let stream = RTCStream()
            var settings = VideoCodecSettings(videoSize: CGSize(width: 64, height: 64), codec: .vp8, codecFactoryIdentifier: factory.identifier)
            try await stream.setVideoSettings(settings)
            if negotiate {
                #expect(await stream.videoSettingsForNegotiation().codec == .vp8)
            } else {
                await stream.setDirection(.sendonly)
            }
            await #expect(throws: (any Error).self) {
                try await stream.setVideoSettings(VideoCodecSettings(videoSize: CGSize(width: 64, height: 64), codec: .vp9, codecFactoryIdentifier: factory.identifier))
            }
            #expect(await stream.videoSettings.codec == .vp8)
            settings.bitRate = 500_000
            try await stream.setVideoSettings(settings)
            #expect(await stream.videoSettings.bitRate == 500_000)
            await stream.close()
            settings.codec = .vp9
            try await stream.setVideoSettings(settings)
            #expect(await stream.videoSettings.codec == .vp9)
            await stream.close()
        }
    }
    @Test func receivedRtpSelectsThePayloadInsteadOfTheFirstOfferedCodec() async throws {
        try await VideoCodecRegistry.shared.register(RTCVPXTestFactory())
        let peer = try RTCPeerConnection(RTCConfiguration(isAutoNegotionEnabled: false))
        defer { peer.close() }
        let stream = RTCStream()
        let track = try peer.addTrack(.video, stream: stream)
        let output = RTCVPXTrackOutput()
        track.delegate = output
        let payloads: [(UInt8, Data)] = [
            (96, Data([0x10, 0x10, 0, 0, 0x9d, 1, 0x2a, 64, 0, 64, 0])),
            (100, Data([0x0c, 0x82, 0x49, 0x83, 0x42, 0x20, 0x03, 0xf0, 0x03, 0xf0])),
        ]
        for (index, value) in payloads.enumerated() {
            let packet = RTPPacket(version: 2, padding: false, extension: false, cc: 0, marker: true,
                payloadType: value.0, sequenceNumber: UInt16(index), timestamp: 90000, ssrc: 1, payload: value.1)
            track.didReceiveMessage(packet.data)
            if value.0 == 96 {
                track.didReceiveMessage(Data([0xa0, 96, 0, 1, 0, 1, 95, 144, 0, 0, 0, 1, 0, 0, 0, 4]))
                let delta = RTPPacket(version: 2, padding: false, extension: false, cc: 0, marker: true,
                    payloadType: 96, sequenceNumber: 2, timestamp: 93000, ssrc: 1, payload: Data([0x10, 1, 0, 0]))
                track.didReceiveMessage(delta.data)
            }
        }
        #expect(output.codecs == [.vp8, .vp8, .vp9])
        await stream.close()
    }
    @Test func registeredVpxPublishingCreatesMatchingNativeOffers() async throws {
        let factory = RTCVPXTestFactory()
        try await VideoCodecRegistry.shared.register(factory)
        for codec in [VideoCodecType.vp8, .vp9] {
            let stream = RTCStream()
            let settings = VideoCodecSettings(videoSize: CGSize(width: 64, height: 64), codec: codec, codecFactoryIdentifier: factory.identifier)
            try await stream.setVideoSettings(settings)
            #expect(await stream.videoSettings.codec == codec)
            let peer = try RTCPeerConnection(RTCConfiguration(isAutoNegotionEnabled: false))
            try peer.addTrack(VideoStreamTrack(settings), stream: stream)
            try peer.setLocalDesciption(.offer)
            for _ in 0..<100 where peer.localDescription.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(peer.localDescription.contains(codec == .vp8 ? "VP8/90000" : "VP9/90000"))
            #expect(peer.localDescription.contains("max-fr=30"))
            #expect(peer.localDescription.contains("max-fs=65536"))
            if codec == .vp9 { #expect(peer.localDescription.contains("profile-id=0")) }
            peer.close()
            await stream.close()
        }
    }
    @Test func receiveOfferIncludesOnlyAvailableVpxDecoders() {
        let basic = RTCPeerConnection.videoMediaDescription(decoding: [.h264])
        #expect(!basic.contains("VP8") && !basic.contains("VP9"))
        let vpx = RTCPeerConnection.videoMediaDescription(decoding: [.h264, .vp8, .vp9])
        #expect(vpx.contains("SAVPF 98 96 100"))
        #expect(vpx.contains("a=rtpmap:96 VP8/90000"))
        #expect(vpx.contains("a=rtpmap:100 VP9/90000"))
        #expect(vpx.contains("a=fmtp:96 max-fr=30;max-fs=65536"))
        #expect(vpx.contains("a=fmtp:100 max-fr=30;max-fs=65536;profile-id=0"))
    }

    @Test func publishingConfigurationUsesTheExplicitCodec() {
        for codec in [VideoCodecType.vp8, .vp9] {
            let configuration = RTCTrackConfiguration(mid: "1", streamId: "test", videoCodecSettings: .init(codec: codec))
            #expect(configuration.profile == (codec == .vp9 ? "max-fr=30;max-fs=65536;profile-id=0" : "max-fr=30;max-fs=65536"))
            #expect(configuration.pt == 98)
        }
    }
    @Test func duplexLifecycle() async {
        let stream = RTCStream()
        await stream.setDirection(.sendrecv)
        #expect(await stream.isSending)
        #expect(await stream.incoming.isRunning)
        await stream.setDirection(.sendrecv)
        await stream.setDirection(.recvonly)
        #expect(await !stream.isSending)
        #expect(await stream.incoming.isRunning)
        await stream.setDirection(.sendonly)
        #expect(await stream.isSending)
        #expect(await !stream.incoming.isRunning)
        await stream.setDirection(.sendrecv)
        await stream.close()
        #expect(await !stream.isSending)
        #expect(await !stream.incoming.isRunning)
        await stream.setDirection(.sendrecv)
        #expect(await stream.isSending)
        #expect(await stream.incoming.isRunning)
        await stream.close()
    }

    @Test func previewInputCannotLeakIntoANewSender() async throws {
        let stream = RTCStream()
        let output = AudioOutput()
        await stream.addOutput(output)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        pcm.frameLength = 960
        pcm.floatChannelData?.pointee.update(repeating: 0.25, count: 960)
        await stream.enqueueThenTransition(pcm, index: 0, to: nil)
        await stream.enqueueThenTransition(pcm, index: 1, to: .sendonly)
        await stream.flushInput()
        #expect(await !stream.hasEncodedInput)
        await stream.enqueueThenTransition(pcm, index: 2, to: .sendonly)
        await stream.enqueueThenTransition(pcm, index: 3, to: .sendrecv)
        await stream.flushInput()
        await stream.setDirection(.recvonly)
        await stream.enqueueThenTransition(pcm, index: 4, to: .sendrecv)
        await stream.enqueueThenTransition(pcm, index: 5, to: .sendrecv)
        await stream.flushInput()
        await stream.close()
        stream.mixer(MediaMixer(captureSessionMode: .manual), didOutput: pcm, when: AVAudioTime(sampleTime: 12 * 960, atRate: 48_000))
        stream.append(pcm, when: AVAudioTime(sampleTime: 13 * 960, atRate: 48_000))
        await stream.flushInput()
        output.times.continuation.finish()
        var times: [Int64] = []
        for await time in output.times.stream { times.append(time) }
        #expect(times == [Int64(4), 5, 6, 7, 10, 11, 12, 13].map { $0 * 960 })
    }

    private final class AudioOutput: StreamOutput {
        let times = AsyncStream<Int64>.makeStream()
        func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
            times.continuation.yield(when.sampleTime)
        }
        func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {}
    }

    @Test(.timeLimit(.minutes(1)))
    func playbackRestartResetsThePreviousAudioNode() async throws {
        let stream = RTCStream()
        let incoming = await stream.incoming
        let engine = AVAudioEngine()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let player = AudioPlayer(audioEngine: engine)
        await stream.setDirection(.recvonly)
        await stream.attachAudioPlayer(player)
        let node = try #require(await incoming.audioPlayerNode)
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        pcm.frameLength = 960
        for _ in 0..<3 {
            await node.enqueue(pcm, when: .init(sampleTime: 0, atRate: 48_000))
            try #require(await player.isConnected(node))
            let stop = Task { await incoming.stopRunning() }
            while await incoming.isRunning { await Task.yield() }
            await incoming.startRunning()
            await stop.value
            #expect(await node.isRunning)
            #expect(await !player.isConnected(node))
        }
        await stream.attachAudioPlayer(nil)
        await stream.close()
    }

    @Test func cancelledPlaybackCannotDeliverIntoTheNextRun() async throws {
        let stream = RTCStream()
        let output = AudioOutput()
        await stream.addOutput(output)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        pcm.frameLength = 960
        await stream.setDirection(.recvonly)
        await stream.setDirection(.inactive)
        await stream.setDirection(.recvonly)
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await stream.didReceive(pcm, when: .init(sampleTime: 0, atRate: 48_000))
        }.value
        await stream.didReceive(pcm, when: .init(sampleTime: 960, atRate: 48_000))
        output.times.continuation.finish()
        var received: [Int64] = []
        for await time in output.times.stream { received.append(time) }
        #expect(received == [960])
        await stream.close()
    }

    @Test func decodedRemoteAudioIsNotReencoded() async throws {
        let stream = RTCStream()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        buffer.frameLength = 960
        await stream.setDirection(.sendrecv)
        await stream.didReceive(buffer, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        #expect(await !stream.hasEncodedInput)
        // Local microphone input still reaches the outgoing encoder.
        stream.append(buffer, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        await stream.flushInput()
        #expect(await stream.hasEncodedInput)
        await stream.close()
    }
}

private extension RTCStream {
    func enqueueThenTransition(_ pcm: AVAudioPCMBuffer, index: Int64, to direction: RTCDirection?) async {
        // Keep the stream actor busy until both inputs have joined the same FIFO.
        let start = index * 2 * 960
        mixer(MediaMixer(captureSessionMode: .manual), didOutput: pcm, when: AVAudioTime(sampleTime: start, atRate: 48_000))
        append(pcm, when: AVAudioTime(sampleTime: start + 960, atRate: 48_000))
        if let direction {
            await setDirection(direction)
        } else {
            await close()
        }
    }

    var isSending: Bool { outgoing.isRunning }
    var hasEncodedInput: Bool { outgoing.audioInputFormat != nil }
}
