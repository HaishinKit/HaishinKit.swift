import CoreVideo

protocol VideoCodecPixelTransfer: AnyObject {
    func convert(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws
}
