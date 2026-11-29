import CoreMedia
import Foundation

public enum VideoCodecError: Swift.Error, Equatable {
    case invalidFactory
    case duplicateFactory(String)
    case notRegistered
    case unsupportedCodec
    case invalidConfiguration
    case invalidInput
    case invalidState
}
