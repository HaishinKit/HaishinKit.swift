import CoreImage
import CoreMedia

extension CMVideoFormatDescription {
    var configurationBox: Data? {
        guard let atoms = CMFormatDescriptionGetExtension(self, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? NSDictionary else {
            return nil
        }
        switch mediaSubType {
        case .h264:
            return atoms["avcC"] as? Data
        case .hevc:
            return atoms["hvcC"] as? Data
        case let type where type.rawValue == kCMVideoCodecType_AV1:
            guard let data = atoms["av1C"] as? Data,
                  let record = AV1DecoderConfigurationRecord(data: data), record.hasValidOBUFraming else { return nil }
            return record.data
        default:
            return nil
        }
    }

    func makeDecodeConfigurtionRecord() -> (any DecoderConfigurationRecord)? {
        guard let configurationBox else {
            return nil
        }
        switch mediaSubType {
        case .h264:
            return AVCDecoderConfigurationRecord(data: configurationBox)
        case .hevc:
            return HEVCDecoderConfigurationRecord(data: configurationBox)
        default:
            return nil
        }
    }
}
