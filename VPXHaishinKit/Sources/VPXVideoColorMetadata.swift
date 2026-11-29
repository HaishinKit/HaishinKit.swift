import CoreMedia
import CoreVideo
import Foundation

/// Per-input metadata; no color transform or range override is performed.
struct VPXVideoColorMetadata {
    private var attachments: [CFString: Any] = [:]

    init(_ format: CMVideoFormatDescription, bitstreamColorSpace: Int32? = nil) {
        let bitstream = Self.bitstreamColors(bitstreamColorSpace)
        let record = Self.record(format)
        let primaries = Self.value(format, key: kCMFormatDescriptionExtension_ColorPrimaries,
            fallback: record.flatMap { CVColorPrimariesGetStringForIntegerCodePoint(Int32($0[7] == 7 ? 6 : $0[7]))?.takeUnretainedValue() }, among: [
                kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferColorPrimaries_EBU_3213,
                kCVImageBufferColorPrimaries_SMPTE_C, kCVImageBufferColorPrimaries_P22,
                kCVImageBufferColorPrimaries_DCI_P3, kCVImageBufferColorPrimaries_P3_D65,
                kCVImageBufferColorPrimaries_ITU_R_2020
            ])
        let transfer = Self.value(format, key: kCMFormatDescriptionExtension_TransferFunction,
            fallback: record.flatMap { Self.transfer($0[8]) }, among: [
                kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_SMPTE_240M_1995,
                kCVImageBufferTransferFunction_UseGamma, kCVImageBufferTransferFunction_sRGB,
                kCVImageBufferTransferFunction_ITU_R_2020, kCVImageBufferTransferFunction_SMPTE_ST_428_1,
                kCVImageBufferTransferFunction_Linear, kCVImageBufferTransferFunction_ITU_R_2100_HLG,
                kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
            ])
        let matrix = Self.value(format, key: kCMFormatDescriptionExtension_YCbCrMatrix,
            fallback: record.flatMap { CVYCbCrMatrixGetStringForIntegerCodePoint(Int32($0[9] == 5 ? 6 : $0[9]))?.takeUnretainedValue() }, among: [
                kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4,
                kCVImageBufferYCbCrMatrix_SMPTE_240M_1995, kCVImageBufferYCbCrMatrix_ITU_R_2020
            ])
        // A recognized HDR transfer is terminal, not permission to fall back to SDR.
        if let transfer, transfer as String == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String ||
            transfer as String == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String { return }
        if let value = primaries ?? bitstream.primaries { attachments[kCVImageBufferColorPrimariesKey] = value }
        if let value = transfer ?? bitstream.transfer { attachments[kCVImageBufferTransferFunctionKey] = value }
        if let value = matrix ?? bitstream.matrix { attachments[kCVImageBufferYCbCrMatrixKey] = value }
        if transfer as String? == kCVImageBufferTransferFunction_UseGamma as String {
            let explicitTransfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            let gamma: NSNumber?
            if explicitTransfer == kCVImageBufferTransferFunction_UseGamma as String {
                gamma = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_GammaLevel) as? NSNumber
            } else {
                // H.273 transfer code points 4 and 5 specify exact display gamma.
                gamma = record.flatMap { $0[8] == 4 ? NSNumber(value: 2.2) : ($0[8] == 5 ? NSNumber(value: 2.8) : nil) }
            }
            if let gamma, CFGetTypeID(gamma) == CFNumberGetTypeID(), gamma.doubleValue.isFinite, gamma.doubleValue > 0 {
                attachments[kCVImageBufferGammaLevelKey] = gamma
            } else {
                attachments.removeValue(forKey: kCVImageBufferTransferFunctionKey)
            }
        }

    }

    func apply(to image: CVPixelBuffer) {
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey,
                    kCVImageBufferYCbCrMatrixKey, kCVImageBufferGammaLevelKey] {
            if let value = attachments[key] { CVBufferSetAttachment(image, key, value as CFTypeRef, .shouldPropagate) }
            else { CVBufferRemoveAttachment(image, key) }
        }
    }

    private static func bitstreamColors(_ colorSpace: Int32?) -> (primaries: CFString?, transfer: CFString?, matrix: CFString?) {
        switch colorSpace {
        case 1: // BT.601 does not distinguish PAL/NTSC primaries.
            return (nil, nil, kCVImageBufferYCbCrMatrix_ITU_R_601_4)
        case 2: // BT.709
            return (kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        case 3: // SMPTE 170M
            return (kCVImageBufferColorPrimaries_SMPTE_C, kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4)
        case 4: // SMPTE 240M
            return (kCVImageBufferColorPrimaries_SMPTE_C, kCVImageBufferTransferFunction_SMPTE_240M_1995, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995)
        case 5: // VP9 does not distinguish BT.2020 constant/nonconstant luminance.
            return (kCVImageBufferColorPrimaries_ITU_R_2020, nil, nil)
        default:
            return (nil, nil, nil)
        }
    }

    private static func transfer(_ code: UInt8) -> CFString? {
        if code == 4 || code == 5 { return kCVImageBufferTransferFunction_UseGamma }
        return CVTransferFunctionGetStringForIntegerCodePoint(Int32(code))?.takeUnretainedValue()
    }

    private static func supported(_ value: CFString?, among values: [CFString]) -> CFString? {
        guard let value, values.contains(where: { $0 as String == value as String }) else { return nil }
        return value
    }

    private static func value(_ format: CMVideoFormatDescription, key: CFString, fallback: CFString?, among values: [CFString]) -> CFString? {
        let explicit = (CMFormatDescriptionGetExtension(format, extensionKey: key) as? String).map { $0 as CFString }
        return supported(explicit, among: values) ?? supported(fallback, among: values)
    }

    private static func record(_ format: CMVideoFormatDescription) -> [UInt8]? {
        guard let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? NSDictionary,
              let data = atoms["vpcC"] as? Data else { return nil }
        let bytes = [UInt8](data)
        guard bytes.count == 12, Array(bytes.prefix(4)) == [1, 0, 0, 0], bytes[4] == 0,
              bytes[6] >> 4 == 8, (bytes[6] >> 1) & 7 <= 1,
              bytes[10] == 0, bytes[11] == 0 else { return nil }
        return bytes
    }
}
