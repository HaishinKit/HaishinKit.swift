import Foundation
import HaishinKit
import Testing
@testable import RTCHaishinKit

@Suite struct RTCVideoSendLimitsTests {
    private func answer(_ parameters: String = "max-fr=30; max-fs=3600", codec: String = "VP8") -> String {
        """
        v=0
        m=audio 9 UDP/TLS/RTP/SAVPF 111
        a=mid:0
        a=fmtp:111 max-fr=1;max-fs=1
        m=video 9 UDP/TLS/RTP/SAVPF 98
        a=mid:1
        a=recvonly
        a=rtpmap:98 \(codec)/90000
        a=fmtp:99 max-fr=1;max-fs=1
        a=fmtp:98 \(parameters)
        """
    }

    @Test func onlyTheAcceptedVideoPayloadSuppliesLimits() throws {
        let limits = try RTCVideoSendLimits(sdp: answer(), mid: "1", codec: .vp8)
        try limits.validate(.init(videoSize: .init(width: 1280, height: 720), codec: .vp8))
        #expect(throws: (any Error).self) {
            try limits.validate(.init(videoSize: .init(width: 1296, height: 720), codec: .vp8))
        }
        #expect(throws: (any Error).self) {
            try limits.validate(.init(videoSize: .init(width: 1280, height: 720), expectedFrameRate: 60, codec: .vp8))
        }
        let narrow = RTCVideoSendLimits(maxFrameRate: nil, maxFrameSize: 3600)
        #expect(throws: (any Error).self) {
            try narrow.validate(.init(videoSize: .init(width: 4096, height: 16), codec: .vp8))
        }
    }

    @Test func missingLimitsDoNotInventAnUpperBoundAndInvalidLimitsFail() throws {
        let unlimited = try RTCVideoSendLimits(sdp: answer("profile-id=0", codec: "VP9"), mid: "1", codec: .vp9)
        try unlimited.validate(.init(videoSize: .init(width: 1920, height: 1080), expectedFrameRate: 60, codec: .vp9))
        for text in ["max-fr=0", "max-fr=-1", "max-fr=nan", "max-fr=30.5", "max-fs=abc", "max-fs=1;max-fs=2", "profile-id=2"] {
            #expect(throws: (any Error).self) {
                try RTCVideoSendLimits(sdp: answer(text, codec: "VP9"), mid: "1", codec: .vp9)
            }
        }
        #expect(throws: (any Error).self) { try RTCVideoSendLimits(sdp: answer(), mid: "2", codec: .vp8) }
        #expect(throws: (any Error).self) { try RTCVideoSendLimits(sdp: answer(), mid: "1", codec: .vp9) }
    }

    @Test func connectionAndLiveUpdatesRejectLimitsWithoutMutatingSettings() async throws {
        let factory = RTCVPXTestFactory()
        try await VideoCodecRegistry.shared.register(factory)
        let stream = RTCStream()
        var settings = VideoCodecSettings(videoSize: .init(width: 64, height: 64), codec: .vp8, codecFactoryIdentifier: factory.identifier)
        try await stream.setVideoSettings(settings)
        let owner = UUID()
        var applied = false
        #expect(throws: (any Error).self) {
            try stream.videoSendState.applyRemote(.init(maxFrameRate: 10, maxFrameSize: 16), for: owner) { applied = true }
        }
        #expect(!applied)
        try stream.videoSendState.applyRemote(.init(maxFrameRate: 30, maxFrameSize: 16), for: owner) { applied = true }
        #expect(applied)
        settings.videoSize = .init(width: 80, height: 64)
        await #expect(throws: (any Error).self) { try await stream.setVideoSettings(settings) }
        #expect(await stream.videoSettings.videoSize.width == 64)
        settings.videoSize = .init(width: 64, height: 64)
        settings.expectedFrameRate = 60
        await #expect(throws: (any Error).self) { try await stream.setVideoSettings(settings) }
        #expect(await stream.videoSettings.expectedFrameRate == nil)
        settings.expectedFrameRate = 30
        settings.bitRate = 500_000
        try await stream.setVideoSettings(settings)
        #expect(await stream.videoSettings.bitRate == 500_000)
        stream.videoSendState.remove(owner)
        settings.expectedFrameRate = 60
        try await stream.setVideoSettings(settings)
        await stream.close()
    }

    @Test func failedNativeDescriptionRestoresThePriorLimits() throws {
        let state = RTCVideoSendState()
        let owner = UUID()
        try state.apply(.init(videoSize: .init(width: 64, height: 64), codec: .vp8)) {}
        try state.applyRemote(.init(maxFrameRate: 60, maxFrameSize: 100), for: owner) {}
        #expect(throws: URLError.self) {
            try state.applyRemote(.init(maxFrameRate: 30, maxFrameSize: 16), for: owner) { throw URLError(.badServerResponse) }
        }
        try state.apply(.init(videoSize: .init(width: 80, height: 64), expectedFrameRate: 60, codec: .vp8)) {}
    }

    @Test func publicPeerRejectsAnOverLimitAnswerBeforeNativeNegotiation() async throws {
        let factory = RTCVPXTestFactory()
        try await VideoCodecRegistry.shared.register(factory)
        let stream = RTCStream()
        let settings = VideoCodecSettings(videoSize: .init(width: 64, height: 64), codec: .vp9, codecFactoryIdentifier: factory.identifier)
        try await stream.setVideoSettings(settings)
        let peer = try RTCPeerConnection(RTCConfiguration(isAutoNegotionEnabled: false))
        defer { peer.close() }
        try peer.addTrack(VideoStreamTrack(settings), stream: stream)
        do {
            try peer.setRemoteDesciption(answer("max-fr=10;max-fs=16;profile-id=0", codec: "VP9"), type: .answer)
            Issue.record("Expected remote frame-rate rejection")
        } catch RTCStream.Error.remoteVideoLimitExceeded(let message) {
            #expect(message.contains("max-fr"))
        }
        await stream.close()
    }
}
