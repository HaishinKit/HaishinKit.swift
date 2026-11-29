/// Errors reported by codec registration, strategy selection, and common lifecycle validation.
/// Native implementations can additionally throw their own allocation or conversion errors.
public enum VideoCodecError: Swift.Error, Equatable {
    /// A factory has an empty identifier or declares no encoding or decoding support.
    case invalidFactory
    /// An explicit registration or the implicit built-in fallback already owns the associated identifier.
    case duplicateFactory(String)
    /// No registered or built-in factory matches the requested format, operation, and identifier.
    case notRegistered
    /// A directly invoked factory cannot provide the requested bitstream format or operation.
    case unsupportedCodec
    /// Common controls or an input converter's dimensions are invalid or unsupported.
    case invalidConfiguration
    /// Input has the wrong media type, codec, pixel format, bit depth, or conversion requirements.
    case invalidInput
    /// The instance is closed, unavailable, or used for an operation that its lifecycle does not allow.
    case invalidState
}
