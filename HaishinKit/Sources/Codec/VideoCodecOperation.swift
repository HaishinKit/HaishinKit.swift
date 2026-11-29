/// The direction of a codec instance's conversion.
public enum VideoCodecOperation: String, Codable, Sendable {
    /// Converts uncompressed image samples into compressed video packets.
    case encode
    /// Converts compressed packets into uncompressed image samples.
    case decode
}
