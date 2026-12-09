import Accelerate
import CoreVideo
import Foundation

final class AcceleratePixelTransfer: PixelTransfer {
    private static let flags = vImage_Flags(kvImageNoFlags)
    private static let bgraOrder: [UInt8] = [3, 2, 1, 0]
    private static let lumaTable = (0...255).map { UInt8(16 + ($0 * 219 + 127) / 255) }
    private static let chromaTable = (0...255).map { UInt8(16 + ($0 * 224 + 127) / 255) }
    private let scalingMode: VideoCodecSettings.ScalingMode
    private var scratch: CVPixelBuffer?
    private var rgbConversion: (matrix: CFString, info: vImage_ARGBToYpCbCr)?

    init(scalingMode: VideoCodecSettings.ScalingMode) {
        self.scalingMode = scalingMode
    }

    func convert(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws {
        let width = source.width
        let height = source.height
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let outputBounds = CGRect(x: 0, y: 0, width: destination.width, height: destination.height)
        guard width.isMultiple(of: 2), height.isMultiple(of: 2) else { throw VideoCodecError.invalidInput }
        let transferFunction = CVBufferCopyAttachment(source, kCVImageBufferTransferFunctionKey, nil) as? String
        guard transferFunction != kCVImageBufferTransferFunction_ITU_R_2100_HLG as String,
              transferFunction != kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String else {
            throw VideoCodecError.invalidInput
        }
        let (inputRect, outputRect) = try regions(source, bounds: bounds, output: outputBounds)

        if inputRect == bounds && outputRect == outputBounds && bounds.size == outputBounds.size {
            try planarize(source, to: destination)
        } else {
            let planar = try planarBuffer(for: source, width: width, height: height)
            try scale(planar, from: inputRect, to: destination, in: outputRect, outputBounds: outputBounds)
        }
        CVBufferPropagateAttachments(source, destination)
        // These keys describe the converted image even when the input marks them as nonpropagating.
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferYCbCrMatrixKey, kCVImageBufferGammaLevelKey] {
            if let value = CVBufferCopyAttachment(source, key, nil) {
                CVBufferSetAttachment(destination, key, value, .shouldPropagate)
            }
        }
        if let transferFunction {
            CVBufferSetAttachment(destination, kCVImageBufferTransferFunctionKey, transferFunction as CFString, .shouldPropagate)
        }
        if source.pixelFormatType == kCVPixelFormatType_32BGRA {
            CVBufferSetAttachment(destination, kCVImageBufferYCbCrMatrixKey, bgraMatrix(source), .shouldPropagate)
        }
        switch scalingMode {
        case .normal:
            scaleAttachments(source, to: destination, bounds: bounds, output: outputBounds)
        case .cropSourceToCleanAperture:
            CVBufferRemoveAttachment(destination, kCVImageBufferCleanApertureKey)
            CVBufferRemoveAttachment(destination, kCVImageBufferPixelAspectRatioKey)
        case .trim, .letterbox:
            CVBufferRemoveAttachment(destination, kCVImageBufferCleanApertureKey)
            if let ratio = CVBufferCopyAttachment(source, kCVImageBufferPixelAspectRatioKey, nil) {
                CVBufferSetAttachment(destination, kCVImageBufferPixelAspectRatioKey, ratio, .shouldPropagate)
            }
        }
    }

    private func scaleAttachments(_ source: CVPixelBuffer, to destination: CVPixelBuffer, bounds: CGRect, output: CGRect) {
        let xScale = output.width / bounds.width
        let yScale = output.height / bounds.height
        if CVBufferCopyAttachment(source, kCVImageBufferCleanApertureKey, nil) != nil {
            let clean = CVImageBufferGetCleanRect(source)
            let aperture: [CFString: CGFloat] = [
                kCVImageBufferCleanApertureWidthKey: clean.width * xScale,
                kCVImageBufferCleanApertureHeightKey: clean.height * yScale,
                kCVImageBufferCleanApertureHorizontalOffsetKey: (clean.midX - bounds.midX) * xScale,
                kCVImageBufferCleanApertureVerticalOffsetKey: (bounds.midY - clean.midY) * yScale
            ]
            CVBufferSetAttachment(destination, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldPropagate)
        }
        if let ratio = CVBufferCopyAttachment(source, kCVImageBufferPixelAspectRatioKey, nil) as? [CFString: Double],
           let horizontal = ratio[kCVImageBufferPixelAspectRatioHorizontalSpacingKey],
           let vertical = ratio[kCVImageBufferPixelAspectRatioVerticalSpacingKey] {
            let scaled: [CFString: Double] = [
                kCVImageBufferPixelAspectRatioHorizontalSpacingKey: horizontal * yScale,
                kCVImageBufferPixelAspectRatioVerticalSpacingKey: vertical * xScale
            ]
            CVBufferSetAttachment(destination, kCVImageBufferPixelAspectRatioKey, scaled as CFDictionary, .shouldPropagate)
        }
    }

    private func bgraMatrix(_ source: CVPixelBuffer) -> CFString {
        let matrix = CVBufferCopyAttachment(source, kCVImageBufferYCbCrMatrixKey, nil) as? String
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String {
            return kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String {
            return kCVImageBufferYCbCrMatrix_ITU_R_2020
        }
        return kCVImageBufferYCbCrMatrix_ITU_R_601_4
    }

    private func conversion(for matrix: CFString) throws -> vImage_ARGBToYpCbCr {
        if let rgbConversion, rgbConversion.matrix == matrix { return rgbConversion.info }
        let red: Float
        let blue: Float
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2 {
            (red, blue) = (0.2126, 0.0722)
        } else if matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 {
            (red, blue) = (0.2627, 0.0593)
        } else {
            (red, blue) = (0.299, 0.114)
        }
        let green: Float = 1 - red - blue
        let cbScale: Float = 0.5 / (1 - blue)
        let crScale: Float = 0.5 / (1 - red)
        var coefficients = vImage_ARGBToYpCbCrMatrix(R_Yp: red, G_Yp: green, B_Yp: blue,
                                                    R_Cb: -red * cbScale, G_Cb: -green * cbScale,
                                                    B_Cb_R_Cr: 0.5, G_Cr: -green * crScale, B_Cr: -blue * crScale)
        var range = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235,
                                           CbCrRangeMax: 240, YpMax: 235, YpMin: 16, CbCrMax: 240, CbCrMin: 16)
        var info = vImage_ARGBToYpCbCr()
        try check(vImageConvert_ARGBToYpCbCr_GenerateConversion(&coefficients, &range, &info,
                                                              kvImageARGB8888, kvImage420Yp8_Cb8_Cr8, Self.flags))
        rgbConversion = (matrix, info)
        return info
    }

    private func planarBuffer(for source: CVPixelBuffer, width: Int, height: Int) throws -> CVPixelBuffer {
        if source.pixelFormatType == kCVPixelFormatType_420YpCbCr8Planar { return source }
        if scratch.map({ $0.width == width && $0.height == height }) != true {
            var buffer: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8Planar,
                                      nil, &buffer) == kCVReturnSuccess else { throw VideoCodecError.invalidInput }
            scratch = buffer
        }
        guard let scratch else { throw VideoCodecError.invalidInput }
        try planarize(source, to: scratch)
        return scratch
    }

    private func regions(_ source: CVPixelBuffer, bounds: CGRect, output: CGRect) throws -> (CGRect, CGRect) {
        guard scalingMode != .normal else { return (bounds, output) }
        let aperture = CVImageBufferGetCleanRect(source)
        // Core Video reports the aperture from the lower left. vImage indexes rows from the top.
        let clean = CGRect(x: aperture.minX, y: bounds.maxY - aperture.maxY,
                           width: aperture.width, height: aperture.height).intersection(bounds)
        guard !clean.isEmpty else { throw VideoCodecError.invalidInput }
        // Trim and letterbox preserve pixel aspect ratio, so both rectangles use the same units.
        let aspect = clean.width / clean.height
        var input = clean
        var target = output
        switch scalingMode {
        case .trim:
            let ratio = (output.width / output.height) / aspect
            let size = CGSize(width: clean.width * min(ratio, 1), height: clean.height * min(1 / ratio, 1))
            input = clean.insetBy(dx: (clean.width - size.width) / 2, dy: (clean.height - size.height) / 2)
        case .letterbox:
            let width = min(output.width, output.height * aspect)
            let height = min(output.height, output.width / aspect)
            target = output.insetBy(dx: (output.width - width) / 2, dy: (output.height - height) / 2)
        case .normal, .cropSourceToCleanAperture:
            break
        }
        // Align crop and padding to the 4:2:0 chroma grid.
        func aligned(_ rect: CGRect, within bounds: CGRect) -> CGRect {
            let x = (rect.minX / 2).rounded() * 2
            let y = (rect.minY / 2).rounded() * 2
            let right = (rect.maxX / 2).rounded() * 2
            let bottom = (rect.maxY / 2).rounded() * 2
            return CGRect(x: x, y: y, width: max(2, right - x), height: max(2, bottom - y)).intersection(bounds)
        }
        let sourceRegion = aligned(input, within: bounds)
        let destinationRegion = aligned(target, within: output)
        guard !sourceRegion.isEmpty, !destinationRegion.isEmpty else { throw VideoCodecError.invalidInput }
        return (sourceRegion, destinationRegion)
    }

    private func planarize(_ source: CVPixelBuffer, to destination: CVPixelBuffer) throws {
        try withLockedBuffers(source, destination) {
            var y = plane(destination, 0)
            var cb = plane(destination, 1)
            var cr = plane(destination, 2)
            switch source.pixelFormatType {
            case kCVPixelFormatType_32BGRA:
                var input = vImage_Buffer(data: source.baseAddress, height: y.height,
                                         width: y.width, rowBytes: source.bytesPerRow)
                var conversion = try conversion(for: bgraMatrix(source))
                try check(vImageConvert_ARGB8888To420Yp8_Cb8_Cr8(&input, &y, &cb, &cr, &conversion,
                                                               Self.bgraOrder, Self.flags))
            case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
                var luma = plane(source, 0)
                let chroma = plane(source, 1)
                var channels: [UnsafeRawPointer?] = [UnsafeRawPointer(chroma.data), UnsafeRawPointer(chroma.data + 1)]
                try withUnsafePointer(to: &cb) { cbPointer in
                    try withUnsafePointer(to: &cr) { crPointer in
                        var planes: [UnsafePointer<vImage_Buffer>?] = [cbPointer, crPointer]
                        try check(vImageConvert_ChunkyToPlanar8(&channels, &planes, 2, 2, cbPointer.pointee.width,
                                                               cbPointer.pointee.height, chroma.rowBytes, Self.flags))
                    }
                }
                if source.pixelFormatType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange {
                    try check(vImageTableLookUp_Planar8(&luma, &y, Self.lumaTable, Self.flags))
                    for component in [cb, cr] {
                        var input = component
                        var output = component
                        try check(vImageTableLookUp_Planar8(&input, &output, Self.chromaTable, Self.flags))
                    }
                } else {
                    try check(vImageCopyBuffer(&luma, &y, 1, Self.flags))
                }
            default:
                throw VideoCodecError.invalidInput
            }
        }
    }

    private func scale(_ source: CVPixelBuffer, from input: CGRect, to destination: CVPixelBuffer,
                       in target: CGRect, outputBounds: CGRect) throws {
        try withLockedBuffers(source, destination) {
            for index in 0..<3 {
                let divisor = index == 0 ? 1 : 2
                var inputPlane = region(plane(source, index), input, divisor: divisor)
                let outputPlane = plane(destination, index)
                if target != outputBounds {
                    for row in 0..<Int(outputPlane.height) {
                        memset(outputPlane.data + row * outputPlane.rowBytes, index == 0 ? 16 : 128, Int(outputPlane.width))
                    }
                }
                var outputRegion = region(outputPlane, target, divisor: divisor)
                try check(vImageScale_Planar8(&inputPlane, &outputRegion, nil, Self.flags))
            }
        }
    }

    private func withLockedBuffers(_ source: CVPixelBuffer, _ destination: CVPixelBuffer,
                                   _ body: () throws -> Void) throws {
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { throw VideoCodecError.invalidInput }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard CVPixelBufferLockBaseAddress(destination, []) == kCVReturnSuccess else { throw VideoCodecError.invalidInput }
        defer { CVPixelBufferUnlockBaseAddress(destination, []) }
        try body()
    }

    private func plane(_ buffer: CVPixelBuffer, _ index: Int) -> vImage_Buffer {
        vImage_Buffer(data: buffer.baseAddress(ofPlane: index),
                      height: vImagePixelCount(buffer.height(ofPlane: index)),
                      width: vImagePixelCount(buffer.width(ofPlane: index)),
                      rowBytes: buffer.bytesPerRow(ofPlane: index))
    }

    private func region(_ buffer: vImage_Buffer, _ rect: CGRect, divisor: Int) -> vImage_Buffer {
        vImage_Buffer(data: buffer.data + Int(rect.minY) / divisor * buffer.rowBytes + Int(rect.minX) / divisor,
                      height: vImagePixelCount(Int(rect.height) / divisor),
                      width: vImagePixelCount(Int(rect.width) / divisor), rowBytes: buffer.rowBytes)
    }

    private func check(_ status: vImage_Error) throws {
        guard status == kvImageNoError else { throw VideoCodecError.invalidInput }
    }
}
