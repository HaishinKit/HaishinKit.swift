#if os(iOS) || os(tvOS) || os(macOS)
import AVFoundation
import SwiftUI

/// A SwiftUI preview backed by a ``MTHKView``.
///
/// Each underlying view connects once. Use a new SwiftUI identity when changing sources.
@preconcurrency @MainActor
public struct MTHKViewRepresentable {
    /// A source that supplies video to a preview.
    public protocol PreviewSource {
        /// Connects a newly created preview on the main actor.
        /// - Parameter view: The preview with its initial settings applied.
        func connect(to view: MTHKView)
    }

    /// The source connected when SwiftUI creates the underlying view.
    public let previewSource: any PreviewSource
    /// How the video fits the preview's bounds.
    public var videoGravity: AVLayerVideoGravity = .resizeAspect

    private var trackSelection: PreviewTrack = .automatic

    /// Creates a preview description. SwiftUI creates the underlying view on demand.
    /// - Parameters:
    ///   - previewSource: The source to connect to the preview.
    ///   - videoGravity: How the video fits the preview. Defaults to `.resizeAspect`.
    public init(previewSource: some PreviewSource, videoGravity: AVLayerVideoGravity = .resizeAspect) {
        self.previewSource = previewSource
        self.videoGravity = videoGravity
    }

    /// Selects the mixer video before connection and whenever SwiftUI updates the preview.
    ///
    /// Omitting this modifier leaves the view's track selection unchanged.
    /// - Parameter id: A source track, `UInt8.max` for mixed video, or `nil` to disable mixer video.
    /// - Returns: A copy of the preview with the requested track selection.
    public func track(_ id: UInt8?) -> Self {
        var preview = self
        preview.trackSelection = .selected(id)
        return preview
    }

    private func makeView() -> MTHKView {
        let view = MTHKView(frame: .zero)
        updateView(view)
        previewSource.connect(to: view)
        return view
    }

    private func updateView(_ view: MTHKView) {
        if case let .selected(id) = trackSelection {
            view.videoTrackId = id
        }
        if view.videoGravity != videoGravity {
            view.videoGravity = videoGravity
        }
    }
}

#if os(macOS)
extension MTHKViewRepresentable: NSViewRepresentable {
    /// The underlying preview view.
    public typealias NSViewType = MTHKView

    /// Creates a preview and connects it to the source.
    /// - Parameter context: The current SwiftUI context.
    /// - Returns: A configured preview for this view identity.
    public func makeNSView(context: Context) -> MTHKView {
        makeView()
    }

    /// Applies the current settings to the connected preview.
    /// - Parameters:
    ///   - nsView: The preview that SwiftUI is reusing.
    ///   - context: The current SwiftUI context.
    public func updateNSView(_ nsView: MTHKView, context: Context) {
        updateView(nsView)
    }
}
#else
extension MTHKViewRepresentable: UIViewRepresentable {
    /// The underlying preview view.
    public typealias UIViewType = MTHKView

    /// Creates a preview and connects it to the source.
    /// - Parameter context: The current SwiftUI context.
    /// - Returns: A configured preview for this view identity.
    public func makeUIView(context: Context) -> MTHKView {
        makeView()
    }

    /// Applies the current settings to the connected preview.
    /// - Parameters:
    ///   - uiView: The preview that SwiftUI is reusing.
    ///   - context: The current SwiftUI context.
    public func updateUIView(_ uiView: MTHKView, context: Context) {
        updateView(uiView)
    }
}
#endif
#endif
