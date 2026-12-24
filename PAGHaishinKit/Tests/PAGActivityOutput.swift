import AVFoundation
import CoreImage
import Foundation
import HaishinKit

// The callback runs on MediaMixer's output lane, not on the UI actor.
final class PAGActivityOutput: MediaMixerOutput, @unchecked Sendable {
    let videoTrackId: UInt8? = .max
    let audioTrackId: UInt8? = nil
    let frames: AsyncStream<CGImage>

    private let context = CIContext()
    private let continuation: AsyncStream<CGImage>.Continuation
    private let lock = NSLock()
    private var lastFrame: TimeInterval = -1

    init() {
        let stream = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
        frames = stream.stream
        continuation = stream.continuation
    }

    func mixer(_ mixer: MediaMixer, didOutput sampleBuffer: CMSampleBuffer) {
        let timestamp = sampleBuffer.presentationTimeStamp.seconds
        guard timestamp.isFinite,
            lock.withLock({
                guard timestamp - lastFrame >= 0.08 else { return false }
                lastFrame = timestamp
                return true
            }), let buffer = sampleBuffer.imageBuffer
        else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        if let rendered = context.createCGImage(image, from: image.extent) {
            continuation.yield(rendered)
        }
    }

    func mixer(_ mixer: MediaMixer, didOutput buffer: AVAudioPCMBuffer, when: AVAudioTime) {}
    func selectTrack(_ id: UInt8?, mediaType: CMFormatDescription.MediaType) async {}
}
