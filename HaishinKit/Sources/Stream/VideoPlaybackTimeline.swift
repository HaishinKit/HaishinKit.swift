import CoreMedia
import Foundation

/// Private sample metadata survives native callbacks through the manager's context.
/// Source epochs belong to a transport; decoded epochs belong to one VideoCodec.
package enum VideoPlaybackTimeline {
    private static let sourceKey = "com.haishinkit.source-video-epoch"
    private static let decodedKey = "com.haishinkit.decoded-video-epoch"

    /// Allocates a new source epoch for an explicit stream replacement or seek.
    package static func newSource() -> Int64 { VideoTimelineEpochCounter.shared.next() }

    package static func source(of sample: CMSampleBuffer) -> Int64? {
        (CMGetAttachment(sample, key: sourceKey as CFString, attachmentModeOut: nil) as? NSNumber)?.int64Value
    }
    package static func setSource(_ value: Int64, on sample: CMSampleBuffer) {
        CMSetAttachment(sample, key: sourceKey as CFString, value: NSNumber(value: value), attachmentMode: kCMAttachmentMode_ShouldNotPropagate)
    }
    static func decoded(of sample: CMSampleBuffer) -> Int64? {
        (CMGetAttachment(sample, key: decodedKey as CFString, attachmentModeOut: nil) as? NSNumber)?.int64Value
    }
    static func setDecoded(_ value: Int64, on sample: CMSampleBuffer) {
        CMSetAttachment(sample, key: decodedKey as CFString, value: NSNumber(value: value), attachmentMode: kCMAttachmentMode_ShouldNotPropagate)
    }
}
