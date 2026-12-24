import CoreMedia
import CoreVideo
import Foundation
import HaishinKit
import Testing

@Suite struct AcceleratePixelTransferTests {
    @Test(arguments: [VideoCodecSettings.ScalingMode.cropSourceToCleanAperture, .trim, .letterbox])
    func offCenterApertureUsesTheCorrectRows(_ mode: VideoCodecSettings.ScalingMode) throws {
        let source = try frame(width: 8, height: 16, attachments: [kCVImageBufferCleanApertureKey: topHalfAperture])
        let output = try convert(source, mode: mode)
        #expect(try luma(output, row: 4) == 32)
    }

    @Test(arguments: [CVAttachmentMode.shouldPropagate, .shouldNotPropagate])
    func letterboxRetainsSourcePixelAspectRatio(_ attachmentMode: CVAttachmentMode) throws {
        let source = try frame(width: 16, height: 8, attachments: [kCVImageBufferPixelAspectRatioKey: widePixels],
                               attachmentMode: attachmentMode)
        let output = try convert(source, mode: .letterbox)
        #expect(CVImageBufferGetDisplaySize(output) == CGSize(width: 16, height: 8))
        #expect(try luma(output, row: 1) == 16)
        let upper = try luma(output, row: 2)
        #expect((20...70).contains(upper))
        let lower = try luma(output, row: 5)
        #expect((170...235).contains(lower))
        #expect(try luma(output, row: 6) == 16)
        let trimmed = try convert(source, mode: .trim)
        #expect(CVImageBufferGetDisplaySize(trimmed) == CGSize(width: 16, height: 8))
        let cropped = try convert(source, mode: .cropSourceToCleanAperture)
        #expect(CVImageBufferGetDisplaySize(cropped) == CGSize(width: 8, height: 8))
    }

    @Test(arguments: [CVAttachmentMode.shouldPropagate, .shouldNotPropagate])
    func normalScalingUpdatesApertureAndPixelAspectRatio(_ attachmentMode: CVAttachmentMode) throws {
        let source = try frame(width: 8, height: 16, attachments: [
            kCVImageBufferCleanApertureKey: topHalfAperture,
            kCVImageBufferPixelAspectRatioKey: widePixels
        ], attachmentMode: attachmentMode)
        let output = try convert(source, mode: .normal)
        #expect(CVImageBufferGetCleanRect(output) == CGRect(x: 0, y: 4, width: 8, height: 4))
        #expect(CVImageBufferGetDisplaySize(output) == CGSize(width: 8, height: 4))
        let sameSize = try convert(source, mode: .normal, size: .init(width: 8, height: 16))
        #expect(CVImageBufferGetCleanRect(sameSize) == CGRect(x: 0, y: 8, width: 8, height: 8))
        #expect(CVImageBufferGetDisplaySize(sameSize) == CGSize(width: 16, height: 8))
    }

    @Test func conversionRetainsColorInterpretation() throws {
        let color: [CFString: CFString] = [
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_sRGB
        ]
        let source = try frame(width: 8, height: 16, attachments: color, attachmentMode: .shouldNotPropagate)
        let output = try convert(source, mode: .normal)
        let attachments = try #require(CVBufferCopyAttachments(output, .shouldPropagate) as? [CFString: String])
        for (key, value) in color {
            #expect(attachments[key] == value as String)
        }
    }

    @Test func nonpropagatingHDRTransferFunctionIsRejected() throws {
        let source = try frame(width: 8, height: 16, attachments: [
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        ], attachmentMode: .shouldNotPropagate)
        #expect(throws: VideoCodecError.invalidInput) {
            _ = try convert(source, mode: .normal)
        }
    }

    private var topHalfAperture: CFDictionary {
        [
            kCVImageBufferCleanApertureWidthKey: 8,
            kCVImageBufferCleanApertureHeightKey: 8,
            kCVImageBufferCleanApertureHorizontalOffsetKey: 0,
            kCVImageBufferCleanApertureVerticalOffsetKey: -4
        ] as CFDictionary
    }

    private var widePixels: CFDictionary {
        [
            kCVImageBufferPixelAspectRatioHorizontalSpacingKey: 2,
            kCVImageBufferPixelAspectRatioVerticalSpacingKey: 1
        ] as CFDictionary
    }

    private func convert(_ source: CMSampleBuffer, mode: VideoCodecSettings.ScalingMode,
                         size: CGSize = .init(width: 8, height: 8)) throws -> CVPixelBuffer {
        let converter = try VideoCodecInputConverter(videoSize: size, scalingMode: mode, strategy: .accelerate)
        return try #require(converter.convert(source).imageBuffer)
    }

    private func luma(_ image: CVPixelBuffer, row: Int) throws -> UInt8 {
        try #require(CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let base = try #require(image.baseAddress(ofPlane: 0))
        return base.load(fromByteOffset: row * image.bytesPerRow(ofPlane: 0) + image.width / 2, as: UInt8.self)
    }

    private func frame(width: Int, height: Int, attachments: [CFString: Any],
                       attachmentMode: CVAttachmentMode = .shouldPropagate) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, nil, &buffer) == kCVReturnSuccess)
        let image = try #require(buffer)
        CVBufferSetAttachments(image, attachments as CFDictionary, attachmentMode)
        try #require(CVPixelBufferLockBaseAddress(image, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        let luma = try #require(image.baseAddress(ofPlane: 0))
        let stride = image.bytesPerRow(ofPlane: 0)
        for row in 0..<height {
            memset(luma + row * stride, row < height / 2 ? 32 : 210, width)
        }
        let chroma = try #require(image.baseAddress(ofPlane: 1))
        memset(chroma, 128, image.bytesPerRow(ofPlane: 1) * image.height(ofPlane: 1))
        var format: CMVideoFormatDescription?
        try #require(CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: image, formatDescriptionOut: &format) == noErr)
        let description = try #require(format)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        try #require(CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: image, formatDescription: description, sampleTiming: &timing, sampleBufferOut: &sample) == noErr)
        return try #require(sample)
    }
}
