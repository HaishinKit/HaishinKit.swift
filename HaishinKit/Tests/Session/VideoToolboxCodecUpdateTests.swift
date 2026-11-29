import Testing
import VideoToolbox
@testable import HaishinKit

@Suite struct VideoToolboxCodecUpdateTests {
    @Test func rejectedNativeUpdatePreservesAcceptedSettingsAndDiscardsPartialSession() throws {
        let native = FailingVTSession(status: kVTPropertyNotSupportedErr)
        let initial = VideoCodecConfiguration()
        let codec = try VideoToolboxCodec(codec: .h264, operation: .encode, configuration: initial, initialSession: native)
        codec.startRunning()
        defer { codec.stopRunning() }
        var next = initial
        next.bitRate = 2_000_000
        next.expectedFrameRate = 60
        do {
            try codec.update(next)
            Issue.record("A rejected native batch must throw")
        } catch let error as VTSessionError {
            guard case .failedToPrepare(let status) = error else { Issue.record("Unexpected error"); return }
            #expect(status == kVTPropertyNotSupportedErr)
        }
        #expect(codec.settings.bitRate == initial.bitRate)
        #expect(codec.settings.expectedFrameRate == initial.expectedFrameRate)
        #expect(codec.session == nil)
        #expect(native.invalidated)
        #expect(native.lastOptions.contains { $0.key == .averageBitRate })
        #expect(native.lastOptions.contains { $0.key == .expectedFrameRate })
    }

    @Test func acceptedNativeUpdateStoresControlsAfterSuccessfulBatch() throws {
        let native = FailingVTSession(status: noErr)
        var configuration = VideoCodecConfiguration()
        let codec = try VideoToolboxCodec(codec: .h264, operation: .encode, configuration: configuration, initialSession: native)
        codec.startRunning()
        defer { codec.stopRunning() }
        configuration.bitRate = 2_000_000
        configuration.expectedFrameRate = 60
        try codec.update(configuration)
        #expect(codec.settings.bitRate == configuration.bitRate)
        #expect(codec.settings.expectedFrameRate == configuration.expectedFrameRate)
        #expect(codec.session != nil)
        #expect(!native.invalidated)
    }
    @Test func notificationDuringUpdateRemainsPendingForTheNextOwnerOperation() throws {
        let native = FailingVTSession(status: noErr)
        var configuration = VideoCodecConfiguration()
        let codec = try VideoToolboxCodec(codec: .h264, operation: .encode, configuration: configuration, initialSession: native)
        codec.startRunning()
        defer { codec.stopRunning() }
        native.onSetOptions = { codec.requestSessionRecreation() }
        configuration.bitRate += 1000
        try codec.update(configuration)
        native.onSetOptions = nil
        #expect(native.updateCount == 1)
        configuration.bitRate += 1000
        try codec.update(configuration)
        // Pending lifecycle invalidation skips mutation of the old session; next input rebuilds it.
        #expect(native.updateCount == 1)
        #expect(codec.settings.bitRate == configuration.bitRate)
    }

}
