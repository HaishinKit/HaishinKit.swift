#if os(macOS)
import AVFoundation
import HaishinKit
import SwiftUI
import Testing

@Suite @MainActor struct PreviewRepresentableTests {
    private final class Source: PiPHKViewRepresentable.PreviewSource, MTHKViewRepresentable.PreviewSource {
        var views: [any MediaMixerOutput] = []
        var initialTracks: [UInt8?] = []

        func connect(to view: PiPHKView) {
            views.append(view)
            initialTracks.append(view.videoTrackId)
        }

        func connect(to view: MTHKView) {
            views.append(view)
            initialTracks.append(view.videoTrackId)
        }
    }

    @Test func pipUpdatesWithoutReconnecting() throws {
        let source = Source()
        try checkUpdates(source) { track, gravity in
            PiPHKViewRepresentable(previewSource: source, videoGravity: gravity).track(track)
        }
        #expect((source.views.first as? PiPHKView)?.videoGravity == .resizeAspectFill)
    }

    @Test func metalUpdatesWithoutReconnecting() throws {
        let source = Source()
        try checkUpdates(source) { track, gravity in
            MTHKViewRepresentable(previewSource: source, videoGravity: gravity).track(track)
        }
        #expect((source.views.first as? MTHKView)?.videoGravity == .resizeAspectFill)
    }

    private func checkUpdates<Preview: View>(_ source: Source, makePreview: (UInt8?, AVLayerVideoGravity) -> Preview) throws {
        let host = makeHost(makePreview(0, .resizeAspect))
        let view = try #require(source.views.first)
        #expect(source.initialTracks == [0])
        host.rootView = makePreview(1, .resizeAspect)
        host.layoutSubtreeIfNeeded()
        #expect(view.videoTrackId == 1)
        host.rootView = makePreview(nil, .resizeAspect)
        host.layoutSubtreeIfNeeded()
        #expect(view.videoTrackId == nil)
        host.rootView = makePreview(.max, .resizeAspectFill)
        host.layoutSubtreeIfNeeded()
        #expect(view.videoTrackId == .max)
        #expect(source.views.count == 1)
    }

    @Test func copiesHaveIndependentViewsAndSelections() throws {
        let source = Source()
        let preview = MTHKViewRepresentable(previewSource: source)
        let first = preview.track(2)
        let second = preview.track(nil)
        try withExtendedLifetime([makeHost(first), makeHost(second)]) {
            try #require(source.views.count == 2)
            #expect(source.initialTracks == [2, nil])
            #expect(source.views[0] !== source.views[1])
            #expect(source.views[0].videoTrackId == 2)
            #expect(source.views[1].videoTrackId == nil)
        }
    }

    @Test func unmodifiedPreviewPreservesSourceSelection() throws {
        let source = Source()
        let host = makeHost(PiPHKViewRepresentable(previewSource: source))
        let view = try #require(source.views.first as? PiPHKView)
        #expect(source.initialTracks == [.max])
        view.videoTrackId = 3
        host.rootView = PiPHKViewRepresentable(previewSource: source, videoGravity: .resize)
        host.layoutSubtreeIfNeeded()
        #expect(view.videoGravity == .resize)
        #expect(view.videoTrackId == 3)
        #expect(source.views.count == 1)
    }

    private func makeHost<Preview: View>(_ preview: Preview) -> NSHostingView<Preview> {
        let host = NSHostingView(rootView: preview)
        host.frame = CGRect(x: 0, y: 0, width: 160, height: 90)
        host.layoutSubtreeIfNeeded()
        return host
    }
}
#endif
