import Combine
import HaishinKit
import SwiftUI

enum ViewType: String, CaseIterable, Identifiable {
    case metal
    case pip

    var id: Self { self }

    var displayName: String {
        switch self {
        case .metal: return "Metal"
        case .pip: return "System PiP"
        }
    }
}

enum AudioSourceServiceMode: String, CaseIterable, Sendable {
    case audioSource
    case audioSourceWithStereo
    case audioEngine
}

@MainActor
final class PreferenceViewModel: ObservableObject {
    private enum Keys {
        static let uri = "pref_stream_uri"
        static let streamName = "pref_stream_name"
        static let softwareVideoCodec = "pref_software_video_codec"
        static let audioFormat = "pref_audio_format"
        static let bitRateMode = "pref_bitrate_mode"
        static let isLowLatencyEnabled = "pref_low_latency"
        static let viewType = "pref_view_type"
        static let audioCaptureMode = "pref_audio_capture_mode"
        static let isDualCameraEnabled = "pref_dual_camera"
        static let isHDREnabled = "pref_hdr_enabled"
    }

    @Published var showPublishSheet: Bool = false

    @Published var uri: String {
        didSet {
            UserDefaults.standard.set(uri, forKey: Keys.uri)
        }
    }
    @Published var streamName: String {
        didSet {
            UserDefaults.standard.set(streamName, forKey: Keys.streamName)
        }
    }

    private(set) var bitRateModes: [VideoCodecSettings.BitRateMode] = [.average]

    // MARK: - AudioCodecSettings.
    @Published var audioFormat: AudioCodecSettings.Format = .aac {
        didSet {
            UserDefaults.standard.set(audioFormat.rawValue, forKey: Keys.audioFormat)
        }
    }

    @Published var softwareVideoCodec: SampleSoftwareVideoCodec = .system {
        didSet {
            UserDefaults.standard.set(softwareVideoCodec.rawValue, forKey: Keys.softwareVideoCodec)
            if softwareVideoCodec != .system {
                isHDREnabled = false
                isLowLatencyRateControlEnabled = false
                if bitRateMode != .average && bitRateMode != .constant { bitRateMode = .average }
            }
        }
    }

    // MARK: - VideoCodecSettings.
    @Published var bitRateMode: VideoCodecSettings.BitRateMode = .average {
        didSet {
            UserDefaults.standard.set(bitRateMode.description, forKey: Keys.bitRateMode)
        }
    }
    @Published var isLowLatencyRateControlEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isLowLatencyRateControlEnabled, forKey: Keys.isLowLatencyEnabled)
        }
    }

    // MARK: - Others
    @Published var viewType: ViewType = .metal {
        didSet {
            UserDefaults.standard.set(viewType.rawValue, forKey: Keys.viewType)
        }
    }
    @Published var audioCaptureMode: AudioSourceServiceMode = .audioEngine {
        didSet {
            UserDefaults.standard.set(audioCaptureMode.rawValue, forKey: Keys.audioCaptureMode)
        }
    }
    @Published var isDualCameraEnabled: Bool = true {
        didSet {
            UserDefaults.standard.set(isDualCameraEnabled, forKey: Keys.isDualCameraEnabled)
        }
    }
    @Published var isHDREnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(isHDREnabled, forKey: Keys.isHDREnabled)
        }
    }

    init() {
        let defaults = UserDefaults.standard

        self.uri = defaults.string(forKey: Keys.uri) ?? Preference.default.uri
        self.streamName = defaults.string(forKey: Keys.streamName) ?? Preference.default.streamName

        if let rawValue = defaults.string(forKey: Keys.audioFormat),
           let format = AudioCodecSettings.Format(rawValue: rawValue) {
            self.audioFormat = format
        }

        if defaults.object(forKey: Keys.isLowLatencyEnabled) != nil {
            self.isLowLatencyRateControlEnabled = defaults.bool(forKey: Keys.isLowLatencyEnabled)
        }

        if let rawValue = defaults.string(forKey: Keys.viewType),
           let type = ViewType(rawValue: rawValue) {
            self.viewType = type
        }

        if let rawValue = defaults.string(forKey: Keys.audioCaptureMode),
           let mode = AudioSourceServiceMode(rawValue: rawValue) {
            self.audioCaptureMode = mode
        }

        if defaults.object(forKey: Keys.isDualCameraEnabled) != nil {
            self.isDualCameraEnabled = defaults.bool(forKey: Keys.isDualCameraEnabled)
        }

        if defaults.object(forKey: Keys.isHDREnabled) != nil {
            self.isHDREnabled = defaults.bool(forKey: Keys.isHDREnabled)
        }

        if #available(iOS 16.0, tvOS 16.0, *) {
            bitRateModes.append(.constant)
        }
        if #available(iOS 26.0, tvOS 26.0, macOS 26.0, *) {
            bitRateModes.append(.variable)
        }
        if let savedMode = defaults.string(forKey: Keys.bitRateMode),
           let mode = bitRateModes.first(where: { $0.description == savedMode }) {
            self.bitRateMode = mode
        }
        if let saved = defaults.string(forKey: Keys.softwareVideoCodec), let codec = SampleSoftwareVideoCodec(rawValue: saved) {
            self.softwareVideoCodec = codec
        }
    }

    func makeVideoCodecSettings(_ settings: VideoCodecSettings) -> VideoCodecSettings {
        var newSettings = settings
        newSettings.bitRateMode = bitRateMode
        newSettings.isLowLatencyRateControlEnabled = isLowLatencyRateControlEnabled
        softwareVideoCodec.apply(to: &newSettings)
        return newSettings
    }

    /// Revalidate immediately before connect so rejected software settings cannot publish defaults.
    func prepareSoftwareVideoForPublishing(_ stream: any StreamConvertible, dynamicRange: DynamicRangeMode) async throws {
        let current = await stream.videoSettings
        guard softwareVideoCodec != .system || current.codec != nil else { return }
        try softwareVideoCodec.validatePublishing(stream: stream, dynamicRange: dynamicRange)
        try await stream.setVideoSettings(makeVideoCodecSettings(current))
    }

    func makeAudioCodecSettings(_ settings: AudioCodecSettings) -> AudioCodecSettings {
        var newSettings = settings
        newSettings.format = audioFormat
        return newSettings
    }

    func makeURL() -> URL? { Self.makeURL(uri: uri, streamName: streamName) }

    /// Builds an ephemeral destination without saving it to user preferences.
    static func makeURL(uri: String, streamName: String) -> URL? {
        guard var components = URLComponents(string: uri),
              components.scheme == "rtmp" || components.scheme == "rtmps" else {
            return URL(string: uri)
        }
        guard !streamName.isEmpty else { return components.url }
        let name = streamName.drop(while: { $0 == "/" })
        guard let suffix = URLComponents(string: "/" + name) else { return nil }
        components.percentEncodedPath += suffix.percentEncodedPath
        let query = [components.percentEncodedQuery, suffix.percentEncodedQuery]
            .compactMap { $0 }.joined(separator: "&")
        components.percentEncodedQuery = query.isEmpty ? nil : query
        components.percentEncodedFragment = suffix.percentEncodedFragment ?? components.percentEncodedFragment
        return components.url
    }
}
