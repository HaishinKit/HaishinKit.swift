import AVFoundation
import Testing

@testable import HaishinKit

@Suite(.timeLimit(.minutes(1))) struct PreviewDeliveryTests {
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

    @MainActor
    @Test func busyViewsKeepOnlyTheNewestWaitingImage() throws {
        try checkBacklog(PiPHKView(frame: .zero))
        #if os(iOS) || os(tvOS) || os(macOS)
        try checkBacklog(MTHKView(frame: .zero))
        #endif
    }

    @MainActor
    private func checkBacklog(_ view: some MediaMixerOutput) throws {
        let mixer = MediaMixer(captureSessionMode: .manual)
        let retained = NSHashTable<NSObject>.weakObjects()
        weak var newest: NSObject?
        // Hold the main actor until all callbacks have returned.
        try autoreleasepool {
            for _ in 0..<32 {
                let sample = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16))
                let image = try #require(sample.imageBuffer)
                let marker = NSObject()
                retained.add(marker)
                newest = marker
                CVBufferSetAttachment(image, "marker" as CFString, marker, .shouldNotPropagate)
                view.mixer(mixer, didOutput: sample)
            }
        }
        withExtendedLifetime(view) {
            #expect(newest != nil)
            #expect(retained.allObjects.count == 1)
        }
    }

    @MainActor
    @Test(arguments: [false, true])
    func previewPreservesCompressedSamplesAndOnlyReplacesImages(replaceDuringDelivery: Bool) async throws {
        let url = try #require(Bundle.module.url(forResource: "SampleVideo_360x240_5mb", withExtension: "mp4"))
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        try #require(reader.startReading())
        defer { reader.cancelReading() }
        // A track can begin with timing markers. Preserve those as well as the first two packets.
        var packets: [CMSampleBuffer] = []
        var payloads = 0
        while payloads < 2, let sample = output.copyNextSampleBuffer() {
            try #require(sample.imageBuffer == nil)
            packets.append(sample)
            if sample.dataBuffer != nil { payloads += 1 }
        }
        try #require(payloads == 2)
        let lastPacket = try #require(packets.last)
        let latest = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16))
        let frames = MediaQueue<CMSampleBuffer>.preview()
        var received: [CMSampleBuffer] = []
        frames.startIsolated { [weak frames] sample in
            MainActor.preconditionIsolated()
            received.append(sample)
            if replaceDuringDelivery, sample === lastPacket {
                // The image behind this packet has not reached the display layer yet.
                frames?.append(latest)
            }
        }
        for packet in packets {
            frames.append(packet)
            frames.append(try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16)))
        }
        if !replaceDuringDelivery { frames.append(latest) }
        // Keep admission open while the packet callback submits the replacement.
        await frames.flush()
        await frames.finish()
        #expect(received.elementsEqual(packets + [latest], by: { $0 === $1 }))
    }

    @ScreenActor
    @Test func screenConsumerResumesOnItsActor() async throws {
        let frames = MediaQueue<CMSampleBuffer>.preview()
        var received: [CMSampleBuffer] = []
        frames.startIsolated {
            ScreenActor.preconditionIsolated()
            received.append($0)
        }
        let first = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 16, height: 16))
        let last = try #require(CMVideoSampleBufferFactory.makeSampleBuffer(width: 32, height: 32))
        await Task.detached { frames.append(first) }.value
        await frames.flush()
        frames.append(first)
        frames.append(last)
        await frames.finish()
        try #require(received.count == 2)
        #expect(received[0] === first)
        #expect(received[1] === last)
    }

    @ScreenActor
    @Test func consumerDoesNotRetainScreenObject() {
        weak var reference: StreamScreenObject?
        do {
            let video = StreamScreenObject()
            reference = video
        }
        #expect(reference == nil)
    }
}
