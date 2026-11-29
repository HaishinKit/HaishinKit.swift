import CoreMedia
import CoreVideo
import Foundation
import HaishinKit
import Testing
import VPXHaishinKit

@Suite struct VPXVideoColorMetadataTests {
    @Test(arguments: VPXVideoCodecSettings.Format.allCases)
    func copiesAtomColorsAndClearsMissingFields(format: VPXVideoCodecSettings.Format) throws {
        let packets = try encode(format, count: 4)
        let decoder = try VPXVideoDecoder(format: format)
        defer { decoder.invalidate() }
        let codes: [[UInt8]?] = [[1, 1, 1], [6, 1, 6], [2, 2, 2], [255, 255, 255]]
        for index in packets.indices {
            let sample = try replaceFormat(packets[index], codes: codes[index])
            let output = try #require(decoder.decode(sample).first)
            switch index {
            case 0: try expectColors(output, ["ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2"])
            case 1: try expectColors(output, ["SMPTE_C", "ITU_R_709_2", "ITU_R_601_4"])
            default: try expectColors(output, [nil, nil, nil])
            }
            #expect(output.presentationTimeStamp == packets[index].presentationTimeStamp)
        }
    }

    @Test func usesExplicitVP9BitstreamWhenContainerOmitsColors() throws {
        let source = try #require(encode(.vp9, count: 1).first)
        var bytes = try #require(source.dataBuffer).dataBytes()
        bytes[4] = (bytes[4] & 0x1F) | 0x40 // VP9 color_space=2 (BT.709), preserve range and dimensions.
        let decoder = try VPXVideoDecoder(format: .vp9)
        defer { decoder.invalidate() }
        let packet = try replaceFormat(source, codes: [2, 2, 2], payload: bytes)
        let first = try #require(decoder.decode(packet).first)
        try expectColors(first, ["ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2"])
        let partialCases: [(UInt8, [String?])] = [
            (0, [nil, nil, nil]),
            (1, [nil, nil, "ITU_R_601_4"]),
            (5, ["ITU_R_2020", nil, nil])
        ]
        for (space, expected) in partialCases {
            var partial = bytes
            partial[4] = (partial[4] & 0x1F) | (space << 5)
            let partialDecoder = try VPXVideoDecoder(format: .vp9)
            defer { partialDecoder.invalidate() }
            let sample = try replaceFormat(source, codes: [2, 2, 2], payload: partial)
            let image = try #require(partialDecoder.decode(sample).first)
            try expectColors(image, expected)
        }
        let secondDecoder = try VPXVideoDecoder(format: .vp9)
        defer { secondDecoder.invalidate() }
        let overridden = try replaceFormat(source, codes: [6, 1, 6], payload: bytes)
        let second = try #require(secondDecoder.decode(overridden).first)
        try expectColors(second, ["SMPTE_C", "ITU_R_709_2", "ITU_R_601_4"])
    }

    @Test(arguments: VPXVideoCodecSettings.Format.allCases)
    func unrecognizedExplicitFieldsFallBackToRecognizedAtomBeforeBitstream(format: VPXVideoCodecSettings.Format) throws {
        let source = try #require(encode(format, count: 1).first)
        var bytes = try #require(source.dataBuffer).dataBytes()
        if format == .vp9 { bytes[4] = (bytes[4] & 0x1F) | 0x40 }
        for fields: [CFString: Any] in [
            [kCMFormatDescriptionExtension_ColorPrimaries: "ColorPrimaries#4",
             kCMFormatDescriptionExtension_TransferFunction: "unknown-transfer",
             kCMFormatDescriptionExtension_YCbCrMatrix: "unknown-matrix"],
            [kCMFormatDescriptionExtension_ColorPrimaries: 255,
             kCMFormatDescriptionExtension_TransferFunction: 255,
             kCMFormatDescriptionExtension_YCbCrMatrix: 255]
        ] {
            let decoder = try VPXVideoDecoder(format: format)
            defer { decoder.invalidate() }
            let packet = try replaceFormat(source, codes: [6, 7, 6], extensions: fields, payload: bytes)
            let output = try #require(decoder.decode(packet).first)
            try expectColors(output, ["SMPTE_C", "SMPTE_240M_1995", "ITU_R_601_4"])
        }
    }

    @Test func preservesRepresentablePALAndSMPTE240CodePoints() throws {
        let source = try #require(encode(.vp9, count: 1).first)
        for (codes, colors, gamma) in [
            ([UInt8(5), 5, 5], ["EBU_3213", "UseGamma", "ITU_R_601_4"], 2.8),
            ([UInt8(7), 4, 6], ["SMPTE_C", "UseGamma", "ITU_R_601_4"], 2.2)
        ] {
            let decoder = try VPXVideoDecoder(format: .vp9)
            defer { decoder.invalidate() }
            let output = try #require(decoder.decode(replaceFormat(source, codes: codes)).first)
            try expectColors(output, colors)
            let image = try #require(output.imageBuffer)
            let actual = try #require(CVBufferGetAttachment(image, kCVImageBufferGammaLevelKey, nil)?.takeUnretainedValue() as? NSNumber)
            #expect(abs(actual.doubleValue - gamma) < 0.000001)
            let description = try #require(output.formatDescription)
            let described = try #require(CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_GammaLevel) as? NSNumber)
            #expect(abs(described.doubleValue - gamma) < 0.000001)
        }
    }

    @Test func invalidExplicitGammaAndHDRNeverFallBackToSDR() throws {
        let source = try #require(encode(.vp9, count: 1).first)
        var bytes = try #require(source.dataBuffer).dataBytes()
        bytes[4] = (bytes[4] & 0x1F) | 0x40
        for gamma: Any in [true, -1.0, Double.nan, Double.infinity, "2.2"] {
            let decoder = try VPXVideoDecoder(format: .vp9)
            defer { decoder.invalidate() }
            let packet = try replaceFormat(source, codes: [6, 5, 6], extensions: [
                kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_UseGamma,
                kCMFormatDescriptionExtension_GammaLevel: gamma
            ], payload: bytes)
            let output = try #require(decoder.decode(packet).first)
            try expectColors(output, ["SMPTE_C", nil, "ITU_R_601_4"])
            let image = try #require(output.imageBuffer)
            #expect(CVBufferGetAttachment(image, kCVImageBufferGammaLevelKey, nil) == nil)
        }
        for code: UInt8 in [16, 18] {
            let decoder = try VPXVideoDecoder(format: .vp9)
            defer { decoder.invalidate() }
            let packet = try replaceFormat(source, codes: [1, code, 1], extensions: [
                kCMFormatDescriptionExtension_TransferFunction: "unknown-transfer"
            ], payload: bytes)
            let output = try #require(decoder.decode(packet).first)
            try expectColors(output, [nil, nil, nil])
        }
    }

    @Test func explicitMetadataOverridesAtomPerFieldAndClearsGamma() throws {
        let packets = try encode(.vp9, count: 4)
        let decoder = try VPXVideoDecoder(format: .vp9)
        defer { decoder.invalidate() }
        let gamma = try replaceFormat(packets[0], codes: [6, 1, 6], extensions: [
            kCMFormatDescriptionExtension_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_UseGamma,
            kCMFormatDescriptionExtension_GammaLevel: 2.2
        ])
        let first = try #require(decoder.decode(gamma).first)
        try expectColors(first, ["ITU_R_709_2", "UseGamma", "ITU_R_601_4"])
        let firstDescription = try #require(first.formatDescription)
        let actualGamma = try #require(CMFormatDescriptionGetExtension(firstDescription, extensionKey: kCMFormatDescriptionExtension_GammaLevel) as? NSNumber)
        #expect(abs(actualGamma.doubleValue - 2.2) < 0.000001)
        let second = try #require(decoder.decode(replaceFormat(packets[1], codes: [6, 1, 6], extensions: [
            kCMFormatDescriptionExtension_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        ])).first)
        try expectColors(second, ["SMPTE_C", "ITU_R_709_2", "ITU_R_709_2"])
        #expect(CMFormatDescriptionGetExtension(try #require(second.formatDescription), extensionKey: kCMFormatDescriptionExtension_GammaLevel) == nil)
        let third = try #require(decoder.decode(replaceFormat(packets[2], codes: nil)).first)
        try expectColors(third, [nil, nil, nil])
        let invalidGamma = try #require(decoder.decode(replaceFormat(packets[3], codes: [6, 1, 6], extensions: [
            kCMFormatDescriptionExtension_TransferFunction: kCVImageBufferTransferFunction_UseGamma
        ])).first)
        try expectColors(invalidGamma, ["SMPTE_C", nil, "ITU_R_601_4"])
        // Retaining an old output must not let subsequent metadata changes alter it.
        try expectColors(first, ["ITU_R_709_2", "UseGamma", "ITU_R_601_4"])
    }

    @Test(arguments: [false, true])
    func preservesPixelValuesAndDecodedRange(fullRange: Bool) throws {
        var packet = try #require(encode(.vp9, count: 1).first)
        if fullRange {
            var bytes = try #require(packet.dataBuffer).dataBytes()
            bytes[4] |= 0x10 // VP9 profile-0 color_range bit.
            packet = try replaceFormat(packet, codes: nil, payload: bytes)
        }
        let plainDecoder = try VPXVideoDecoder(format: .vp9)
        let taggedDecoder = try VPXVideoDecoder(format: .vp9)
        defer { plainDecoder.invalidate(); taggedDecoder.invalidate() }
        let plain = try #require(plainDecoder.decode(packet).first)
        let tagged = try #require(taggedDecoder.decode(replaceFormat(packet, codes: [1, 1, 1], fullRange: fullRange)).first)
        try expectColors(tagged, ["ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2"])
        let plainImage = try #require(plain.imageBuffer)
        let taggedImage = try #require(tagged.imageBuffer)
        let expected = fullRange ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        #expect(CVPixelBufferGetPixelFormatType(taggedImage) == expected)
        #expect(try visibleBytes(plainImage) == visibleBytes(taggedImage))
        #expect(plain.presentationTimeStamp == tagged.presentationTimeStamp)
        #expect(plain.duration == tagged.duration)
    }

    @Test(arguments: VPXVideoCodecSettings.Format.allCases)
    func registeredStrategyPreservesColors(format: VPXVideoCodecSettings.Format) async throws {
        let packet = try replaceFormat(#require(encode(format, count: 1).first), codes: [1, 1, 1])
        let registry = VideoCodecRegistry()
        try await registry.register(VPXVideoCodecFactory())
        let decoder = try await registry.make(.init(rawValue: format.codecType), operation: .decode)
        let output = await decoder.outputStream
        let reader = Task { var samples: [CMSampleBuffer] = []; for await sample in output { samples.append(sample) }; return samples }
        try await decoder.append(packet)
        try await decoder.finish()
        let samples = await reader.value
        #expect(samples.count == 1)
        try expectColors(#require(samples.first), ["ITU_R_709_2", "ITU_R_709_2", "ITU_R_709_2"])
    }

    private func expectColors(_ sample: CMSampleBuffer, _ expected: [String?]) throws {
        let image = try #require(sample.imageBuffer)
        let description = try #require(sample.formatDescription)
        let keys = [(kCVImageBufferColorPrimariesKey, kCMFormatDescriptionExtension_ColorPrimaries),
                    (kCVImageBufferTransferFunctionKey, kCMFormatDescriptionExtension_TransferFunction),
                    (kCVImageBufferYCbCrMatrixKey, kCMFormatDescriptionExtension_YCbCrMatrix)]
        for (index, keys) in keys.enumerated() {
            let imageValue = CVBufferGetAttachment(image, keys.0, nil)?.takeUnretainedValue() as? String
            let formatValue = CMFormatDescriptionGetExtension(description, extensionKey: keys.1) as? String
            #expect(imageValue == expected[index])
            #expect(formatValue == expected[index])
        }
    }

    private func replaceFormat(_ sample: CMSampleBuffer, codes: [UInt8]?, extensions: [CFString: Any] = [:], payload: Data? = nil, fullRange: Bool = false) throws -> CMSampleBuffer {
        var fields = extensions
        if let codes {
            let atom = Data([1, 0, 0, 0, 0, 0, fullRange ? 0x83 : 0x82] + codes + [0, 0])
            fields[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = ["vpcC": atom]
        }
        let original = try #require(sample.formatDescription)
        var description: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: CMFormatDescriptionGetMediaSubType(original),
            width: 64, height: 48, extensions: fields as CFDictionary, formatDescriptionOut: &description)
        #expect(status == noErr)
        var block = sample.dataBuffer
        if let payload {
            block = payload.makeBlockBuffer()
        }
        var size = payload?.count ?? sample.totalSampleSize
        var timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: sample.presentationTimeStamp, decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: try #require(description),
            sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &result)
        #expect(createStatus == noErr)
        return try #require(result)
    }

    private func visibleBytes(_ image: CVPixelBuffer) throws -> Data {
        #expect(CVPixelBufferLockBaseAddress(image, .readOnly) == noErr)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        var result = Data()
        for plane in 0..<2 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(image, plane))
            let width = CVPixelBufferGetWidthOfPlane(image, plane) * (plane == 0 ? 1 : 2)
            for row in 0..<CVPixelBufferGetHeightOfPlane(image, plane) {
                result.append(Data(bytes: base.advanced(by: row * CVPixelBufferGetBytesPerRowOfPlane(image, plane)), count: width))
            }
        }
        return result
    }

    private func encode(_ format: VPXVideoCodecSettings.Format, count: Int) throws -> [CMSampleBuffer] {
        let encoder = try VPXVideoEncoder(settings: .init(videoSize: .init(width: 64, height: 48), format: format))
        defer { encoder.invalidate() }
        var output: [CMSampleBuffer] = []
        for index in 0..<count { output += try encoder.encode(frame(index)) }
        output += try encoder.finish()
        return output
    }

    private func frame(_ index: Int) throws -> CMSampleBuffer {
        var pixel: CVPixelBuffer?
        #expect(CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_420YpCbCr8Planar, nil, &pixel) == noErr)
        let image = try #require(pixel)
        #expect(CVPixelBufferLockBaseAddress(image, []) == noErr)
        for plane in 0..<3 {
            let bytes = try #require(CVPixelBufferGetBaseAddressOfPlane(image, plane))
            memset(bytes, plane == 0 ? Int32(64 + index) : 128,
                CVPixelBufferGetBytesPerRowOfPlane(image, plane) * CVPixelBufferGetHeightOfPlane(image, plane))
        }
        CVPixelBufferUnlockBaseAddress(image, [])
        var description: CMVideoFormatDescription?
        #expect(CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: image, formatDescriptionOut: &description) == noErr)
        var timing = CMSampleTimingInfo(duration: .init(value: 1, timescale: 30), presentationTimeStamp: .init(value: Int64(index), timescale: 30), decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        let status = CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: image,
            formatDescription: try #require(description), sampleTiming: &timing, sampleBufferOut: &result)
        #expect(status == noErr)
        return try #require(result)
    }
}
