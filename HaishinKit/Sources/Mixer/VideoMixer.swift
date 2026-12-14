import CoreImage
import CoreMedia
import Foundation

protocol VideoMixerDelegate: AnyObject {
    func videoMixer(_ videoMixer: VideoMixer<Self>, track: UInt8, didInput sampleBuffer: CMSampleBuffer)
    func videoMixer(_ videoMixer: VideoMixer<Self>, didOutput sampleBuffer: CMSampleBuffer)
}

private let kVideoMixer_lockFlags = CVPixelBufferLockFlags(rawValue: .zero)

final class VideoMixer<T: VideoMixerDelegate> {
    // Hardware callbacks and manual MediaMixer input use different executors.
    // Keep synchronous delivery, including delegate reads of the current format.
    private let lock = NSRecursiveLock()
    private weak var outputDelegate: T?
    var delegate: T? {
        get { lock.withLock { outputDelegate } }
        set { lock.withLock { outputDelegate = newValue } }
    }
    private var configuration: VideoMixerSettings = .default
    var settings: VideoMixerSettings {
        get { lock.withLock { configuration } }
        set { lock.withLock { configuration = newValue } }
    }
    private var formats: [UInt8: CMFormatDescription] = [:]
    var inputFormats: [UInt8: CMFormatDescription] { lock.withLock { formats } }
    private var currentPixelBuffer: CVPixelBuffer?

    func append(_ track: UInt8, sampleBuffer: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        formats[track] = sampleBuffer.formatDescription
        outputDelegate?.videoMixer(self, track: track, didInput: sampleBuffer)
        switch configuration.mode {
        case .offscreen:
            break
        case .passthrough:
            if configuration.mainTrack == track {
                outputSampleBuffer(sampleBuffer)
            }
        }
    }

    func reset(_ track: UInt8) {
        lock.withLock { formats[track] = nil }
    }

    @inline(__always)
    private func outputSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        defer {
            currentPixelBuffer = sampleBuffer.imageBuffer
        }
        guard configuration.isMuted else {
            outputDelegate?.videoMixer(self, didOutput: sampleBuffer)
            return
        }
        do {
            try sampleBuffer.imageBuffer?.mutate(kVideoMixer_lockFlags) { imageBuffer in
                try imageBuffer.copy(currentPixelBuffer)
            }
            outputDelegate?.videoMixer(self, didOutput: sampleBuffer)
        } catch {
            logger.warn(error)
        }
    }
}
