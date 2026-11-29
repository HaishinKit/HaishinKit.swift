import AOMHaishinKit
import HaishinKit
import RTMPHaishinKit
import SwiftUI
import VPXHaishinKit

/// One registration task per process, shared by every sample window.
nonisolated enum SampleCodecs {
    static let ready = Task {
        try await VideoCodecRegistry.shared.register(AOMVideoCodecFactory())
        try await VideoCodecRegistry.shared.register(VPXVideoCodecFactory())
    }
}

/// Prevents stream creation and capability snapshots before registration finishes.
struct SampleCodecReadyView<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var ready = false
    @State private var failure: String?

    var body: some View {
        Group {
            if ready {
                content()
            } else if let failure {
                VStack {
                    Text(String(localized: "Could not initialize video codecs.", table: "CodecSupport"))
                    Text(failure)
                }
            } else {
                ProgressView()
            }
        }
        .task {
            do {
                try await SampleCodecs.ready.value
                ready = true
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

nonisolated enum SampleSoftwareVideoCodec: String, CaseIterable, Identifiable {
    case system, av1, vp8, vp9
    var id: Self { self }
    var label: String {
        switch self {
        case .system: return String(localized: "Default (VideoToolbox)", table: "CodecSupport")
        case .av1: return "AV1 (AOM)"
        case .vp8: return "VP8 (VPX)"
        case .vp9: return "VP9 (VPX)"
        }
    }
    var codec: VideoCodecType? {
        switch self {
        case .system: return nil
        case .av1: return .av1
        case .vp8: return .vp8
        case .vp9: return .vp9
        }
    }
    func validatePublishing(stream: any StreamConvertible, dynamicRange: DynamicRangeMode) throws {
        guard self != .system else { return }
        guard stream is RTMPStream else { throw SampleCodecError.rtmpRequired }
        guard dynamicRange == .sdr else { throw SampleCodecError.sdrRequired }
    }

    func apply(to settings: inout VideoCodecSettings) {
        settings.codec = codec
        settings.codecFactoryIdentifier = self == .system ? nil : (self == .av1 ? "aom" : "vpx")
        if self != .system {
            settings.isHardwareAcceleratedEnabled = false
            settings.isLowLatencyRateControlEnabled = false
            // These software encoders expose average/constant, not VideoToolbox variable rate control.
            if settings.bitRateMode != .average && settings.bitRateMode != .constant { settings.bitRateMode = .average }
        }
    }
}

struct SampleSoftwareCodecPicker: View {
    @Binding var selection: SampleSoftwareVideoCodec
    var body: some View {
        Picker(String(localized: "Video codec", table: "CodecSupport"), selection: $selection) {
            ForEach(SampleSoftwareVideoCodec.allCases) { codec in Text(codec.label).tag(codec) }
        }
        Text(String(localized: "AOM/VPX publishing uses 8-bit SDR over Enhanced RTMP. SRT and WebRTC do not support these formats in this sample. Changes apply to the next connection.", table: "CodecSupport"))
            .font(.caption).foregroundStyle(.secondary)
    }
}

nonisolated enum SampleCodecError: LocalizedError, CustomStringConvertible, Equatable {
    case rtmpRequired, sdrRequired
    var errorDescription: String? {
        switch self {
        case .rtmpRequired: return String(localized: "AV1/VP8/VP9 publishing requires an RTMP or RTMPS connection.", table: "CodecSupport")
        case .sdrRequired: return String(localized: "AOM/VPX publishing requires SDR. Disable HDR before publishing.", table: "CodecSupport")
        }
    }
    var description: String { errorDescription ?? "" }
}
