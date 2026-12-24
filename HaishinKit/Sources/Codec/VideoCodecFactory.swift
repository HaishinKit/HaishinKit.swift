/// A Sendable factory that creates fresh, caller-confined processing strategies.
/// Factories may be shared application-wide; mutable native codec instances must not be shared.
public protocol VideoCodecFactory: Sendable {
    /// A stable, nonempty application-wide registration and selection identifier.
    var identifier: String { get }
    /// Supported formats, snapshotted at registration. At least one set must be nonempty.
    var capabilities: VideoCodecCapabilities { get }

    /// Allocates an independent strategy for one format and conversion direction.
    /// - Parameters:
    ///   - codec: The bitstream format to encode or decode.
    ///   - operation: The direction of conversion for the instance's lifetime.
    ///   - configuration: Common encoder controls; decoder implementations may ignore them.
    /// - Returns: A fresh strategy that the caller must confine to one serial executor.
    /// - Throws: An unsupported-format, invalid-configuration, or native allocation error.
    /// Implementations must release native resources on destruction and support repeatable invalidation.
    func make(_ codec: VideoCodecType, operation: VideoCodecOperation,
              configuration: VideoCodecConfiguration) throws -> any VideoCodecConvertible
}
