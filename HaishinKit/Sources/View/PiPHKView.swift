#if os(iOS) || os(tvOS) || os(visionOS)
import AVFoundation
import Foundation
import UIKit

/// Displays mixer or stream video using an `AVSampleBufferDisplayLayer`.
///
/// When the main actor is busy, only the latest waiting image is kept.
/// Compressed samples stay in submission order for decoding by the display layer.
public class PiPHKView: UIView {
    /// The view’s background color.
    public static var defaultBackgroundColor: UIColor = .black

    /// Returns the class used to create the layer for instances of this class.
    override public class var layerClass: AnyClass {
        AVSampleBufferDisplayLayer.self
    }

    /// The view’s Core Animation layer used for rendering.
    override public var layer: AVSampleBufferDisplayLayer {
        super.layer as! AVSampleBufferDisplayLayer
    }

    private nonisolated let trackSelection = MixerTrackSelection(audioTrackId: nil)
    private nonisolated let frames = MediaQueue<CMSampleBuffer>.preview()

    /// A value that specifies how the video is displayed within a player layer’s bounds.
    public var videoGravity: AVLayerVideoGravity = .resizeAspect {
        didSet {
            layer.videoGravity = videoGravity
        }
    }

    /// Initializes and returns a newly allocated view object with the specified frame rectangle.
    override public init(frame: CGRect) {
        super.init(frame: frame)
        configurePreview()
    }

    /// Returns an object initialized from data in a given unarchiver.
    public required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        configurePreview()
    }

    private func configurePreview() {
        backgroundColor = Self.defaultBackgroundColor
        layer.backgroundColor = Self.defaultBackgroundColor.cgColor
        layer.videoGravity = videoGravity
        startPreview()
    }
}
#else

import AppKit
import AVFoundation

/// Displays mixer or stream video using an `AVSampleBufferDisplayLayer`.
///
/// When the main actor is busy, only the latest waiting image is kept.
/// Compressed samples stay in submission order for decoding by the display layer.
public class PiPHKView: NSView {
    /// The view’s background color.
    public static var defaultBackgroundColor: NSColor = .black

    /// A value that specifies how the video is displayed within a player layer’s bounds.
    public var videoGravity: AVLayerVideoGravity = .resizeAspect {
        didSet {
            layer?.setValue(videoGravity, forKey: "videoGravity")
        }
    }

    private nonisolated let trackSelection = MixerTrackSelection(audioTrackId: nil)
    private nonisolated let frames = MediaQueue<CMSampleBuffer>.preview()

    /// Initializes and returns a newly allocated view object with the specified frame rectangle.
    override public init(frame: CGRect) {
        super.init(frame: frame)
        configurePreview()
    }

    /// Returns an object initialized from data in a given unarchiver.
    public required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        configurePreview()
    }

    private func configurePreview() {
        wantsLayer = true
        layer = AVSampleBufferDisplayLayer()
        layer?.backgroundColor = PiPHKView.defaultBackgroundColor.cgColor
        layer?.setValue(videoGravity, forKey: "videoGravity")
        startPreview()
    }
}

#endif

private extension PiPHKView {
    func startPreview() {
        frames.startIsolated { [weak self] sampleBuffer in
            guard let self else { return }
            #if os(macOS)
            (self.layer as? AVSampleBufferDisplayLayer)?.enqueue(sampleBuffer)
            self.needsDisplay = true
            #else
            self.layer.enqueue(sampleBuffer)
            self.setNeedsDisplay()
            #endif
        }
    }
}

extension PiPHKView: MediaMixerOutput {
    // MARK: MediaMixerOutput
    /// The source track, `UInt8.max` for mixed video (the default), or `nil` to disable video.
    /// The mixer reads the selection synchronously before each delivery.
    nonisolated public var videoTrackId: UInt8? {
        get { trackSelection.videoTrackId }
        set { trackSelection.selectTrack(newValue, mediaType: .video) }
    }

    /// The mixer audio selection. Defaults to `nil`. The view ignores delivered audio.
    nonisolated public var audioTrackId: UInt8? {
        get { trackSelection.audioTrackId }
        set { trackSelection.selectTrack(newValue, mediaType: .audio) }
    }

    /// Selects the mixer video to display.
    /// - Parameters:
    ///   - id: A source track, `UInt8.max` for mixed video, or `nil` to disable video.
    ///   - mediaType: Only `.video` changes the selection.
    public func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) async {
        if mediaType == .video {
            videoTrackId = id
        }
    }

    /// Ignores audio from the mixer.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {
    }

    /// Queues a read-only mixer sample for display on the main actor.
    nonisolated public func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        frames.append(sampleBuffer)
    }
}

extension PiPHKView: StreamOutput {
    // MARK: StreamOutput
    /// Ignores audio from the stream.
    nonisolated public func stream(_ stream: some StreamConvertible, didOutput audio: AVAudioBuffer, when: AVAudioTime) {
    }

    /// Queues a read-only stream sample for display on the main actor.
    nonisolated public func stream(_ stream: some StreamConvertible, didOutput video: CMSampleBuffer) {
        frames.append(video)
    }
}
