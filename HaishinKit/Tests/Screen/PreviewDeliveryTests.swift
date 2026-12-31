import AVFoundation
import Testing

@testable import HaishinKit

@Suite struct PreviewDeliveryTests {
    @MainActor
    @Test func mixerReadsCurrentViewTracksSynchronously() async {
        let pip = PiPHKView(frame: .zero)
        await checkTracks(pip) {
            pip.videoTrackId = 2
            pip.audioTrackId = .max
        }
        #if os(iOS) || os(tvOS) || os(macOS)
        let metal = MTHKView(frame: .zero)
        await checkTracks(metal) {
            metal.videoTrackId = 2
            metal.audioTrackId = .max
        }
        #endif
    }

    @MainActor
    private func checkTracks(_ output: any MediaMixerOutput, update: () -> Void) async {
        #expect(output.videoTrackId == .max)
        #expect(output.audioTrackId == nil)
        update()
        #expect(output.videoTrackId == 2)
        #expect(output.audioTrackId == .max)
        await output.selectTrack(nil, mediaType: .audio)
        await output.selectTrack(nil, mediaType: .video)
        #expect(output.videoTrackId == nil)
        #expect(output.audioTrackId == .max)
    }
}
