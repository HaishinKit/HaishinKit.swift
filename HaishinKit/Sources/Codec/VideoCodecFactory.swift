import CoreMedia
import Foundation

/// A factory creates fresh strategies, never shared mutable native codec instances.
public protocol VideoCodecFactory: Sendable {
    var identifier: String { get }
    var capabilities: VideoCodecCapabilities { get }
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
              configuration: VideoCodecConfiguration) throws -> any VideoCodec
}
