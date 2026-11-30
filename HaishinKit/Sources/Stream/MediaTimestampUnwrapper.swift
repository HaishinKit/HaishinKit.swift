import Foundation

/// Extends a transport clock while preserving small backwards presentation steps.
/// Adjacent clock observations must be less than half a counter period apart.
package struct MediaTimestampUnwrapper {
    private let modulus: Int64
    private var reference: Int64?

    /// Creates a clock for the transport's unsigned counter width (1...62 bits).
    package init(bits: Int) {
        precondition((1...62).contains(bits))
        modulus = Int64(1) << bits
    }

    /// Returns a signed, extended tick count nearest the previous observation.
    /// Small backwards steps are retained; a counter wrap advances to the next cycle.
    package mutating func unwrap(_ raw: UInt64) -> Int64 {
        let result = project(raw, near: reference ?? Int64(raw % UInt64(modulus)))
        reference = result
        return result
    }

    /// Projects another field of the same clock, such as PTS relative to DTS.
    /// This does not advance the reference clock.
    package func project(_ raw: UInt64, near: Int64) -> Int64 {
        let value = Int64(raw % UInt64(modulus))
        let base = ((near % modulus) + modulus) % modulus
        var delta = value - base
        if delta > modulus / 2 { delta -= modulus }
        if delta < -modulus / 2 { delta += modulus }
        return near + delta
    }
}
