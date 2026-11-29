import CoreMedia
import CoreVideo
import Foundation

/// Per-input metadata; no color transform or range override is performed.
struct VPXVideoColorMetadata {
    private var attachments: [CFString: Any] = [:]

    init(_ format: CMVideoFormatDescription) {
        let record = Self.record(format)
        let primaries = Self.value(format, key: kCMFormatDescriptionExtension_ColorPrimaries,
            fallback: record.flatMap { CVColorPrimariesGetStringForIntegerCodePoint(Int32($0[7]))?.takeUnretainedValue() })
        let transfer = Self.value(format, key: kCMFormatDescriptionExtension_TransferFunction,
            fallback: record.flatMap { CVTransferFunctionGetStringForIntegerCodePoint(Int32($0[8]))?.takeUnretainedValue() })
        let matrix = Self.value(format, key: kCMFormatDescriptionExtension_YCbCrMatrix,
            fallback: record.flatMap { CVYCbCrMatrixGetStringForIntegerCodePoint(Int32($0[9]))?.takeUnretainedValue() })
        // This change preserves SDR only; do not label 8-bit decoder output as HDR.
        if let transfer, transfer as String == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String ||
            transfer as String == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String { return }
        let supportedPrimaries = Self.supported(primaries, among: [
            kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferColorPrimaries_EBU_3213,
            kCVImageBufferColorPrimaries_SMPTE_C, kCVImageBufferColorPrimaries_P22,
            kCVImageBufferColorPrimaries_DCI_P3, kCVImageBufferColorPrimaries_P3_D65,
            kCVImageBufferColorPrimaries_ITU_R_2020
        ])
        let supportedTransfer = Self.supported(transfer, among: [
            kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_SMPTE_240M_1995,
            kCVImageBufferTransferFunction_UseGamma, kCVImageBufferTransferFunction_sRGB,
            kCVImageBufferTransferFunction_ITU_R_2020, kCVImageBufferTransferFunction_SMPTE_ST_428_1,
            kCVImageBufferTransferFunction_Linear
        ])
        let supportedMatrix = Self.supported(matrix, among: [
            kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4,
            kCVImageBufferYCbCrMatrix_SMPTE_240M_1995, kCVImageBufferYCbCrMatrix_ITU_R_2020
        ])
        if let supportedPrimaries { attachments[kCVImageBufferColorPrimariesKey] = supportedPrimaries }
        if let supportedTransfer { attachments[kCVImageBufferTransferFunctionKey] = supportedTransfer }
        if let supportedMatrix { attachments[kCVImageBufferYCbCrMatrixKey] = supportedMatrix }
        if transfer as String? == kCVImageBufferTransferFunction_UseGamma as String,
           let gamma = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_GammaLevel) as? NSNumber,
           gamma.doubleValue.isFinite, gamma.doubleValue > 0 {
            attachments[kCVImageBufferGammaLevelKey] = gamma
        } else if transfer as String? == kCVImageBufferTransferFunction_UseGamma as String {
            attachments.removeValue(forKey: kCVImageBufferTransferFunctionKey)
        }
    }

    func apply(to image: CVPixelBuffer) {
        for key in [kCVImageBufferColorPrimariesKey, kCVImageBufferTransferFunctionKey,
                    kCVImageBufferYCbCrMatrixKey, kCVImageBufferGammaLevelKey] {
            if let value = attachments[key] { CVBufferSetAttachment(image, key, value as CFTypeRef, .shouldPropagate) }
            else { CVBufferRemoveAttachment(image, key) }
        }
    }

    private static func supported(_ value: CFString?, among values: [CFString]) -> CFString? {
        guard let value, values.contains(where: { $0 as String == value as String }) else { return nil }
        return value
    }

    private static func value(_ format: CMVideoFormatDescription, key: CFString, fallback: CFString?) -> CFString? {
        if let explicit = CMFormatDescriptionGetExtension(format, extensionKey: key) {
            return (explicit as? String).map { $0 as CFString }
        }
        return fallback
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
