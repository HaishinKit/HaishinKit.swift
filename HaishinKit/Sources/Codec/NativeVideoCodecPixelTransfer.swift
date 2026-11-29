import Foundation
import CoreVideo
import VideoToolbox

@available(iOS 16, tvOS 16, *)
final class NativeVideoCodecPixelTransfer: VideoCodecPixelTransfer {
    private let session: VTPixelTransferSession
    init(scalingMode: VideoCodecSettings.ScalingMode) throws {
        var result: VTPixelTransferSession?
        guard VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &result) == noErr, let result else {
            throw VideoCodecError.invalidConfiguration
        }
        session = result
        guard VTSessionSetProperty(session, key: kVTPixelTransferPropertyKey_ScalingMode,
                                   value: scalingMode.rawValue as CFString) == noErr else { throw VideoCodecError.invalidConfiguration }
    }
    deinit { VTPixelTransferSessionInvalidate(session) }
    func convert(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws {
        guard VTPixelTransferSessionTransferImage(session, from: source, to: destination) == noErr else { throw VideoCodecError.invalidInput }
    }
}
