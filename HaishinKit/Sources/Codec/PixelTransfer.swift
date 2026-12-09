import CoreVideo

protocol PixelTransfer: AnyObject {
    func convert(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws
}
