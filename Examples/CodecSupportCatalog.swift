import AudioToolbox
import Foundation
import HaishinKit
import VideoToolbox

/// OS and registered factory declarations, not a successful conversion or transport test.
struct CodecSupportReport: Sendable {
    enum Availability: Sendable {
        case listed
        case notListed
        case unknown
    }

    enum Acceleration: Sendable, Equatable {
        case hardware
        case software
        case unspecified
    }

    struct Encoder: Sendable, Identifiable {
        let id: String
        let name: String
        let acceleration: Acceleration
    }

    struct Video: Sendable, Identifiable {
        let id: UInt32
        let name: String
        let encoding: Availability
        let encoders: [Encoder]
        let hardwareDecode: Bool
    }

    struct Audio: Sendable, Identifiable {
        let id: UInt32
        let name: String
        let encoding: Availability
        let decoding: Availability
    }

    struct Failure: Sendable, Identifiable {
        let id: String
        let status: OSStatus
    }

    struct OptionalModule: Sendable, Identifiable {
        let id: String
        let linked: Bool
        let factory: VideoCodecFactoryInfo?
    }

    let modules: [OptionalModule]
    let video: [Video]
    let audio: [Audio]
    let failures: [Failure]
}

nonisolated enum CodecSupportCatalog {
    private static let videoNames: [(UInt32, String)] = [
        (fourCC("avc1"), "H.264 / AVC"), (fourCC("hvc1"), "H.265 / HEVC"),
        (fourCC("av01"), "AV1"), (fourCC("vp08"), "VP8"), (fourCC("vp09"), "VP9"),
        (fourCC("apcn"), "Apple ProRes 422"), (fourCC("ap4h"), "Apple ProRes 4444"),
        (fourCC("jpeg"), "JPEG"),
    ]
    private static let audioNames: [(UInt32, String)] = [
        (kAudioFormatMPEG4AAC, "AAC"), (kAudioFormatMPEG4AAC_HE, "HE-AAC"),
        (kAudioFormatMPEG4AAC_HE_V2, "HE-AAC v2"), (kAudioFormatMPEG4AAC_ELD, "AAC-ELD"),
        (kAudioFormatOpus, "Opus"), (kAudioFormatAppleLossless, "Apple Lossless"),
        (kAudioFormatFLAC, "FLAC"), (kAudioFormatMPEGLayer3, "MP3"),
        (kAudioFormatLinearPCM, "Linear PCM"), (kAudioFormatAC3, "AC-3"),
        (kAudioFormatEnhancedAC3, "E-AC-3"), (kAudioFormatULaw, "G.711 µ-law"),
        (kAudioFormatALaw, "G.711 A-law"),
    ]

    static func read() async -> CodecSupportReport {
        let factories = await VideoCodecRegistry.shared.factories
        // Target-owned flags track linked products; canImport can see stale/shared build artifacts.
        #if EXAMPLE_HAS_AOM
            let aomLinked = true
        #else
            let aomLinked = false
        #endif
        #if EXAMPLE_HAS_VPX
            let vpxLinked = true
        #else
            let vpxLinked = false
        #endif
        let modules: [CodecSupportReport.OptionalModule] = [
            .init(id: "AOMHaishinKit", linked: aomLinked, factory: factories.first { $0.identifier == "aom" }),
            .init(id: "VPXHaishinKit", linked: vpxLinked, factory: factories.first { $0.identifier == "vpx" }),
        ]
        var failures: [CodecSupportReport.Failure] = []
        var list: CFArray?
        let options = [kVTVideoEncoderListOption_IncludeStandardDefinitionDVEncoders as String: true] as CFDictionary
        let videoStatus = VTCopyVideoEncoderList(options, &list)
        let records = list as? [[String: Any]] ?? []
        let videoAvailable = videoStatus == noErr && list != nil
        if !videoAvailable {
            failures.append(.init(id: "VTCopyVideoEncoderList", status: videoStatus == noErr ? OSStatus(kAudio_ParamError) : videoStatus))
        }
        let encoderFormats = formatIDs(kAudioFormatProperty_EncodeFormatIDs, failures: &failures)
        let decoderFormats = formatIDs(kAudioFormatProperty_DecodeFormatIDs, failures: &failures)
        let videoTypes = Set(videoNames.map(\.0) + records.compactMap { ($0[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value })
        let video = ordered(videoTypes, names: videoNames).map { type in
            let matching = records.filter { ($0[kVTVideoEncoderList_CodecType as String] as? NSNumber)?.uint32Value == type }
            let encoders = matching.map { record in
                let name = record[kVTVideoEncoderList_EncoderName as String] as? String ?? formatCode(type)
                return CodecSupportReport.Encoder(
                    id: record[kVTVideoEncoderList_EncoderID as String] as? String ?? name,
                    name: name,
                    acceleration: (record[kVTVideoEncoderList_IsHardwareAccelerated as String] as? NSNumber).map { $0.boolValue ? .hardware : .software } ?? .unspecified
                )
            }
            return CodecSupportReport.Video(
                id: type,
                name: videoNames.first { $0.0 == type }?.1 ?? matching.first?[kVTVideoEncoderList_CodecName as String] as? String ?? formatCode(type),
                encoding: videoAvailable ? (encoders.isEmpty ? .notListed : .listed) : .unknown,
                encoders: encoders,
                hardwareDecode: VTIsHardwareDecodeSupported(type)
            )
        }
        let audioTypes = Set(audioNames.map(\.0)).union(encoderFormats ?? []).union(decoderFormats ?? [])
        let audio = ordered(audioTypes, names: audioNames).map { type in
            CodecSupportReport.Audio(
                id: type, name: audioNames.first { $0.0 == type }?.1 ?? formatCode(type),
                encoding: availability(type, in: encoderFormats), decoding: availability(type, in: decoderFormats)
            )
        }
        return CodecSupportReport(modules: modules, video: video, audio: audio, failures: failures)
    }

    static func formatCode(_ value: UInt32) -> String {
        let bytes = stride(from: 24, through: 0, by: -8).map { UInt8((value >> $0) & 0xff) }
        guard bytes.allSatisfy({ (32...126).contains($0) }) else {
            return String(format: "0x%08X", value)
        }
        return "‘\(String(bytes: bytes, encoding: .ascii) ?? "")’"
    }

    private static func fourCC(_ string: String) -> UInt32 {
        string.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private static func ordered(_ types: Set<UInt32>, names: [(UInt32, String)]) -> [UInt32] {
        let known = names.map(\.0).filter { types.contains($0) }
        return known + types.subtracting(known).sorted()
    }

    private static func availability(_ type: UInt32, in formats: Set<UInt32>?) -> CodecSupportReport.Availability {
        guard let formats else { return .unknown }
        return formats.contains(type) ? .listed : .notListed
    }

    private static func formatIDs(_ property: AudioFormatPropertyID, failures: inout [CodecSupportReport.Failure]) -> Set<UInt32>? {
        var size: UInt32 = 0
        var status = AudioFormatGetPropertyInfo(property, 0, nil, &size)
        let operation = property == kAudioFormatProperty_EncodeFormatIDs ? "AudioConverter encode formats" : "AudioConverter decode formats"
        guard status == noErr, size.isMultiple(of: UInt32(MemoryLayout<UInt32>.size)) else {
            failures.append(.init(id: operation, status: status == noErr ? OSStatus(kAudio_ParamError) : status))
            return nil
        }
        if size == 0 { return [] }
        let capacity = size
        var values = [UInt32](repeating: 0, count: Int(size) / MemoryLayout<UInt32>.size)
        status = values.withUnsafeMutableBytes { buffer in
            AudioFormatGetProperty(property, 0, nil, &size, buffer.baseAddress!)
        }
        guard status == noErr, size <= capacity, size.isMultiple(of: UInt32(MemoryLayout<UInt32>.size)) else {
            failures.append(.init(id: operation, status: status == noErr ? OSStatus(kAudio_ParamError) : status))
            return nil
        }
        return Set(values.prefix(Int(size) / MemoryLayout<UInt32>.size))
    }
}

extension CodecSupportReport {
    nonisolated static func formats(_ formats: Set<VideoCodecType>) -> String {
        formats.sorted { $0.rawValue < $1.rawValue }.map { codec in
            switch codec {
            case .h264: return "H.264"
            case .hevc: return "HEVC"
            case .av1: return "AV1"
            case .vp8: return "VP8"
            case .vp9: return "VP9"
            default: return CodecSupportCatalog.formatCode(codec.rawValue)
            }
        }.joined(separator: ", ")
    }

    /// Stable English field labels make reports from different app locales comparable.
    nonisolated func textReport(platform: String, osVersion: String, simulated: Bool) -> String {
        var lines = [
            "HaishinKit system codec report",
            "Platform: \(platform)",
            "OS: \(osVersion)",
            "Runtime: \(simulated ? "Simulator (not a physical device report)" : "Native")",
            "Device reports do not guarantee app, protocol, profile or resolution support.",
            "Hardware decode is checked for common and encoder-listed formats only; this is not a complete decoder inventory.",
            "Software video decoding and actual audio conversions are not tested.",
            "", "[Optional video modules]",
        ]
        for module in modules {
            lines.append("\(module.id): linked=\(module.linked), registered=\(module.factory != nil)")
            if let factory = module.factory {
                lines.append("  Declared encode: \(Self.formats(factory.capabilities.encoding))")
                lines.append("  Declared decode: \(Self.formats(factory.capabilities.decoding))")
            }
        }
        lines += ["Using optional codecs through VideoCodecRegistry requires explicit factory registration; direct encoder/decoder use does not. OS queries exclude optional codecs.", "", "[VideoToolbox video]"]
        for codec in video {
            lines.append("\(codec.name) (\(CodecSupportCatalog.formatCode(codec.id)))")
            lines.append("  Encode: \(codec.encoding.reportLabel)")
            lines.append("  Hardware decode: \(codec.hardwareDecode ? "Available" : "Not reported")")
            for encoder in codec.encoders {
                let kind: String
                switch encoder.acceleration {
                case .hardware: kind = "Hardware"
                case .software: kind = "Software"
                case .unspecified: kind = "Unspecified"
                }
                lines.append("  Encoder: \(encoder.name) | \(encoder.id) | \(kind)")
            }
        }
        lines += ["", "[AudioConverter input/output formats]"]
        for codec in audio {
            lines.append("\(codec.name) (\(CodecSupportCatalog.formatCode(codec.id)))")
            lines.append("  Encode: \(codec.encoding.reportLabel); Decode: \(codec.decoding.reportLabel)")
        }
        lines += ["", "[Query errors]"]
        if failures.isEmpty { lines.append("None") }
        for failure in failures { lines.append("\(failure.id): \(failure.status)") }
        return lines.joined(separator: "\n") + "\n"
    }
}

private extension CodecSupportReport.Availability {
    nonisolated var reportLabel: String {
        switch self {
        case .listed: return "Listed"
        case .notListed: return "Not listed"
        case .unknown: return "Unknown"
        }
    }
}
