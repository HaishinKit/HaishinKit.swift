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
            #expect(configuration.profile == (codec == .vp9 ? "profile-id=0" : nil))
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

    @Test func decodedRemoteAudioIsNotReencoded() async throws {
        let stream = RTCStream()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        buffer.frameLength = 960
        await stream.setDirection(.sendrecv)
        await stream.didReceive(buffer, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        #expect(await !stream.hasEncodedInput)
        // Local microphone input still reaches the outgoing encoder.
        await stream.append(buffer, when: AVAudioTime(sampleTime: 0, atRate: 48_000))
        #expect(await stream.hasEncodedInput)
        await stream.close()
    }
}

private struct RTCVPXTestFactory: VideoCodecFactory {
    let identifier = "rtc-vpx-" + UUID().uuidString
    let capabilities = VPXVideoCodecFactory().capabilities
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation, configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible {
        try VPXVideoCodecFactory().make(codec, operation: operation, configuration: configuration)
    }
}

private final class RTCVPXTrackOutput: RTCTrackDelegate {
    var codecs: [VideoCodecType] = []
    func track(_ track: RTCTrack, readyStateChanged readyState: RTCTrack.ReadyState) {}
    func track(_ track: RTCTrack, didOutput buffer: CMSampleBuffer) {
        if let description = buffer.formatDescription { codecs.append(VideoCodecType(rawValue: description.mediaSubType.rawValue)) }
    }
    func track(_ track: RTCTrack, didOutput buffer: AVAudioCompressedBuffer, when: AVAudioTime) {}
}

private extension RTCStream {
    var isSending: Bool { outgoing.isRunning }
    var hasEncodedInput: Bool { outgoing.audioInputFormat != nil }
}
