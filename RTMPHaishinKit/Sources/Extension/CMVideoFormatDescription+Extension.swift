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
        case let type where type.rawValue == RTMPVideoFourCC.vp8.rawValue || type.rawValue == RTMPVideoFourCC.vp9.rawValue:
            let transfer = CMFormatDescriptionGetExtension(self, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            guard transfer != kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String,
                  transfer != kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String,
                  let atom = atoms["vpcC"] as? Data, atom.starts(with: [1, 0, 0, 0]),
                  let record = VPDecoderConfigurationRecord(data: atom) else { return nil }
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
