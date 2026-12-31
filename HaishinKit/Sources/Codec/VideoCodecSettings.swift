import Foundation
import VideoToolbox

/// Constraints on the video codec compression settings.
public struct VideoCodecSettings: Codable, Sendable {
    /// Minimum input interval, in seconds, approximating 30 frames per second.
    public static let frameInterval30 = (1 / 30) - 0.001
    /// Minimum input interval, in seconds, approximating 10 frames per second.
    public static let frameInterval10 = (1 / 10) - 0.001
    /// Minimum input interval, in seconds, approximating 5 frames per second.
    public static let frameInterval05 = (1 / 05) - 0.001
    /// Minimum input interval, in seconds, approximating 1 frames per second.
    public static let frameInterval01 = (1 / 01) - 0.001

    /// Default profile-based VideoToolbox settings, with no explicit registered codec selection.
    public static let `default` = VideoCodecSettings()

    /// Selects the native VideoToolbox rate-control property.
    public struct BitRateMode: Sendable, CustomStringConvertible, Codable, Hashable, Equatable {
        /// Compares the underlying VideoToolbox rate-control keys.
        /// - Parameters:
        ///   - lhs: The first rate-control mode.
        ///   - rhs: The second rate-control mode.
        /// - Returns: `true` when both modes name the same native property key.
        public static func == (lhs: VideoCodecSettings.BitRateMode, rhs: VideoCodecSettings.BitRateMode) -> Bool {
            lhs.key == rhs.key
        }

        /// The average bit rate.
        public static let average = BitRateMode(key: .averageBitRate)

        /// The constant bit rate.
        @available(iOS 16.0, tvOS 16.0, macOS 13.0, *)
        public static let constant = BitRateMode(key: .constantBitRate)

        /// The variable bit rate.
        /// - seealso: [kVTCompressionPropertyKey_VariableBitRate](https://developer.apple.com/documentation/videotoolbox/kvtcompressionpropertykey_variablebitrate)
        @available(iOS 26.0, tvOS 26.0, macOS 26.0, *)
        public static let variable = BitRateMode(key: .variableBitRate)

        let key: VTSessionOptionKey

        /// The underlying VideoToolbox property-key name, suitable for diagnostics.
        public var description: String {
            key.CFString as String
        }

        /// Adds the native property-key name to a hasher, consistently with equality.
        /// - Parameter hasher: The hasher to update.
        public func hash(into hasher: inout Hasher) {
            return hasher.combine(description)
        }
    }

    /**
     * The scaling mode.
     * - seealso: https://developer.apple.com/documentation/videotoolbox/kvtpixeltransferpropertykey_scalingmode
     * - seealso: https://developer.apple.com/documentation/videotoolbox/vtpixeltransfersession/pixel_transfer_properties/scaling_mode_constants
     */
    public enum ScalingMode: String, Codable, Sendable {
        /// kVTScalingMode_Normal
        case normal = "Normal"
        /// kVTScalingMode_Letterbox
        case letterbox = "Letterbox"
        /// kVTScalingMode_CropSourceToCleanAperture
        case cropSourceToCleanAperture = "CropSourceToCleanAperture"
        /// kVTScalingMode_Trim
        case trim = "Trim"
    }

    /// The type of the VideoToolboxCodec supports format.
    package enum Format: Codable, Sendable, CaseIterable {
        case h264
        case hevc

        #if os(macOS)
        var encoderID: NSString {
            switch self {
            case .h264:
                #if arch(arm64)
                return NSString(string: "com.apple.videotoolbox.videoencoder.ave.avc")
                #else
                return NSString(string: "com.apple.videotoolbox.videoencoder.h264.gva")
                #endif
            case .hevc:
                return NSString(string: "com.apple.videotoolbox.videoencoder.ave.hevc")
            }
        }
        #endif

        var codecType: UInt32 {
            switch self {
            case .h264:
                return kCMVideoCodecType_H264
            case .hevc:
                return kCMVideoCodecType_HEVC
            }
        }
    }

    /// Explicit bitstream selection for registered or built-in codec strategies.
    /// Nil preserves profileLevel-based VideoToolbox behavior. Registration does not bypass transport format gates.
    public var codec: VideoCodecType? {
        didSet {
            format = codec == .hevc || (codec == nil && profileLevel.contains("HEVC")) ? .hevc : .h264
        }
    }
    /// Optional exact factory identifier used with a non-nil `codec` selection.
    /// Nil uses registration priority and the built-in fallback; an identifier without `codec` is rejected.
    public var codecFactoryIdentifier: String?

    /// Requested output dimensions, in pixels; the chosen implementation validates its size limits.
    public var videoSize: CGSize
    /// Target encoded video throughput, in bits per second.
    public var bitRate: Int
    /// The H.264/HEVC profile level for the legacy VideoToolbox path when `codec` is nil.
    /// Use `kVTProfileLevel_HEVC_Main10_AutoLevel` for HDR (HLG) streaming.
    public var profileLevel: String {
        didSet {
            if codec == .hevc || (codec == nil && profileLevel.contains("HEVC")) {
                format = .hevc
            } else {
                format = .h264
            }
        }
    }
    /// Input fitting behavior for VideoToolbox encoding or supported software input conversion.
    public var scalingMode: ScalingMode
    /// Requested encoder rate control; registered strategies support only the common modes they implement.
    public var bitRateMode: BitRateMode
    /// Maximum requested keyframe interval, in seconds; actual keyframe cadence is implementation-dependent.
    ///
    /// - Note: With a value of 2 at 30 fps, camera frames encoded with the default rate control got a keyframe about
    ///   every 32 frames, not every 60, on an iPhone 14 Pro (iOS 27.0.1, 27.2) and an iPhone 15 (iOS 27.0.1). With
    ///   ``isLowLatencyRateControlEnabled`` the iPhone 15 kept the 2 s interval.
    public var maxKeyFrameIntervalDuration: Int32
    /// Legacy VideoToolbox frame-reordering preference; nil selects the profile-dependent default.
    public var allowFrameReordering: Bool? // swiftlint:disable:this discouraged_optional_boolean
    /// Legacy VideoToolbox rate-limit pair: byte budget and time window in seconds.
    /// Zero components select automatically derived values; registered common strategies do not receive this option.
    public var dataRateLimits: [Double]?
    /// Specifies the low-latency rate control for an encoder.
    ///
    /// If VideoToolbox has no low-latency encoder, as on the iOS Simulator, the default rate control is used.
    public var isLowLatencyRateControlEnabled: Bool
    /// Whether the legacy macOS VideoToolbox path requests a hardware encoder; other factories ignore this option.
    public var isHardwareAcceleratedEnabled: Bool
    /// Minimum interval in seconds between images submitted to the encoder.
    ///
    /// The first eligible image in each timestamp epoch needs no preceding interval.
    /// A positive value accepts subsequent images at or beyond the interval measured
    /// from the last submitted image. For example, a 20 ms minimum accepts every other
    /// image from evenly spaced 60 fps input, yielding 30 fps.
    /// Zero disables throttling. The default VideoToolbox path still requires increasing
    /// timestamps. Explicitly selected codecs apply their own timestamp requirements.
    public var frameInterval: Double = 0.0
    /// Expected frames per second. Nil leaves the legacy hint unset and uses 30 for registered common strategies.
    public var expectedFrameRate: Double?

    package var format: Format = .h264

    /// Creates stream encoding settings without allocating a native codec.
    /// The stream validates transport support and registered strategy setup when applying the settings.
    /// - Parameters:
    ///   - videoSize: Requested dimensions; defaults to 854 × 480 pixels.
    ///   - bitRate: Target bits per second; defaults to 640,000.
    ///   - profileLevel: H.264/HEVC profile used when no explicit codec is selected.
    ///   - scalingMode: Input fitting mode; defaults to trim.
    ///   - bitRateMode: Requested rate control; defaults to average.
    ///   - maxKeyFrameIntervalDuration: Maximum requested interval; defaults to 2 seconds.
    ///   - allowFrameReordering: Legacy VideoToolbox override; nil uses the profile default.
    ///   - dataRateLimits: Legacy VideoToolbox byte-budget/window pair; zero components choose derived values.
    ///   - isLowLatencyRateControlEnabled: Whether the legacy path requests low-latency control, with native fallback.
    ///   - isHardwareAcceleratedEnabled: Hardware encoder preference for the legacy macOS path.
    ///   - expectedFrameRate: Optional frame-rate hint; registered common strategies use 30 when nil.
    ///   - codec: Optional explicit bitstream; nil preserves profile-based VideoToolbox selection.
    ///   - codecFactoryIdentifier: Optional exact strategy identifier, valid only with an explicit codec.
    public init(
        videoSize: CGSize = .init(width: 854, height: 480),
        bitRate: Int = 640 * 1000,
        profileLevel: String = kVTProfileLevel_H264_Baseline_3_1 as String,
        scalingMode: ScalingMode = .trim,
        bitRateMode: BitRateMode = .average,
        maxKeyFrameIntervalDuration: Int32 = 2,
        // swiftlint:disable discouraged_optional_boolean
        allowFrameReordering: Bool? = nil,
        // swiftlint:enable discouraged_optional_boolean
        dataRateLimits: [Double]? = [0.0, 0.0],
        isLowLatencyRateControlEnabled: Bool = false,
        isHardwareAcceleratedEnabled: Bool = true,
        expectedFrameRate: Double? = nil,
        codec: VideoCodecType? = nil,
        codecFactoryIdentifier: String? = nil
    ) {
        self.codec = codec
        self.codecFactoryIdentifier = codecFactoryIdentifier
        self.videoSize = videoSize
        self.bitRate = bitRate
        self.profileLevel = profileLevel
        self.scalingMode = scalingMode
        self.bitRateMode = bitRateMode
        self.maxKeyFrameIntervalDuration = maxKeyFrameIntervalDuration
        self.allowFrameReordering = allowFrameReordering
        self.dataRateLimits = dataRateLimits
        self.isLowLatencyRateControlEnabled = isLowLatencyRateControlEnabled
        self.isHardwareAcceleratedEnabled = isHardwareAcceleratedEnabled
        self.expectedFrameRate = expectedFrameRate
        if codec == .hevc || (codec == nil && profileLevel.contains("HEVC")) {
            self.format = .hevc
        }
    }

    /// Creates settings using the initializer signature available in 2.3.2.
    ///
    /// Preserves references to the initializer as a function value. Calls that
    /// omit arguments use the initializer with defaults. Codec and factory remain
    /// unset, retaining legacy profile-based selection and validation by the stream.
    /// - Parameters:
    ///   - videoSize: Requested output dimensions, in pixels.
    ///   - bitRate: Target throughput, in bits per second.
    ///   - profileLevel: VideoToolbox H.264/HEVC profile and level.
    ///   - scalingMode: How input images fit the output dimensions.
    ///   - bitRateMode: Encoder rate-control mode.
    ///   - maxKeyFrameIntervalDuration: Requested keyframe interval, in seconds.
    ///   - allowFrameReordering: Reordering preference; nil uses the profile default.
    ///   - dataRateLimits: Legacy byte-budget/window pair; nil leaves it unset.
    ///   - isLowLatencyRateControlEnabled: Whether to request low-latency encoding.
    ///   - isHardwareAcceleratedEnabled: Legacy macOS hardware encoder preference.
    ///   - expectedFrameRate: Optional input cadence hint, in frames per second.
    public init(
        videoSize: CGSize, bitRate: Int, profileLevel: String,
        scalingMode: ScalingMode, bitRateMode: BitRateMode,
        maxKeyFrameIntervalDuration: Int32, allowFrameReordering: Bool?,
        dataRateLimits: [Double]?, isLowLatencyRateControlEnabled: Bool,
        isHardwareAcceleratedEnabled: Bool, expectedFrameRate: Double?
    ) {
        self.init(videoSize: videoSize, bitRate: bitRate, profileLevel: profileLevel,
            scalingMode: scalingMode, bitRateMode: bitRateMode,
            maxKeyFrameIntervalDuration: maxKeyFrameIntervalDuration,
            allowFrameReordering: allowFrameReordering, dataRateLimits: dataRateLimits,
            isLowLatencyRateControlEnabled: isLowLatencyRateControlEnabled,
            isHardwareAcceleratedEnabled: isHardwareAcceleratedEnabled,
            expectedFrameRate: expectedFrameRate, codec: nil, codecFactoryIdentifier: nil)
    }

    func invalidateSession(_ rhs: VideoCodecSettings) -> Bool {
        return !(videoSize == rhs.videoSize &&
                    maxKeyFrameIntervalDuration == rhs.maxKeyFrameIntervalDuration &&
                    scalingMode == rhs.scalingMode &&
                    allowFrameReordering == rhs.allowFrameReordering &&
                    bitRateMode == rhs.bitRateMode &&
                    profileLevel == rhs.profileLevel &&
                    dataRateLimits == rhs.dataRateLimits &&
                    isLowLatencyRateControlEnabled == rhs.isLowLatencyRateControlEnabled &&
                    isHardwareAcceleratedEnabled == rhs.isHardwareAcceleratedEnabled
        )
    }

    func apply(_ codec: VideoToolboxCodec, rhs: VideoCodecSettings) {
        if bitRate != rhs.bitRate {
            logger.info("bitRate change from ", rhs.bitRate, " to ", bitRate)
            let option = VTSessionOption(key: bitRateMode.key, value: NSNumber(value: bitRate))
            _ = codec.session?.setOption(option)
        }
        if expectedFrameRate != rhs.expectedFrameRate {
            let value = if let expectedFrameRate { expectedFrameRate } else { 0.0 }
            let option = VTSessionOption(key: .expectedFrameRate, value: value as CFNumber)
            _ = codec.session?.setOption(option)
        }
    }

    // https://developer.apple.com/documentation/videotoolbox/encoding_video_for_live_streaming
    func makeOptions() -> Set<VTSessionOption> {
        let isBaseline = profileLevel.contains("Baseline")
        var options = Set<VTSessionOption>([
            .init(key: .realTime, value: kCFBooleanTrue),
            .init(key: .profileLevel, value: profileLevel as NSObject),
            .init(key: bitRateMode.key, value: NSNumber(value: bitRate)),
            .init(key: .maxKeyFrameIntervalDuration, value: NSNumber(value: maxKeyFrameIntervalDuration)),
            .init(key: .allowFrameReordering, value: (allowFrameReordering ?? !isBaseline) as NSObject),
            .init(key: .pixelTransferProperties, value: [
                "ScalingMode": scalingMode.rawValue
            ] as NSObject)
        ])
        if bitRateMode == .average {
            if let dataRateLimits, dataRateLimits.count == 2 {
                var limits = [Double](repeating: 0.0, count: 2)
                limits[0] = dataRateLimits[0] == 0 ? Double(bitRate) / 8 * 1.5 : dataRateLimits[0]
                limits[1] = dataRateLimits[1] == 0 ? Double(1.0) : dataRateLimits[1]
                options.insert(.init(key: .dataRateLimits, value: limits as NSArray))
            }
        }
        #if os(macOS)
        if isHardwareAcceleratedEnabled {
            options.insert(.init(key: .encoderID, value: format.encoderID))
            options.insert(.init(key: .enableHardwareAcceleratedVideoEncoder, value: kCFBooleanTrue))
            options.insert(.init(key: .requireHardwareAcceleratedVideoEncoder, value: kCFBooleanTrue))
        }
        #endif
        if !isBaseline && profileLevel.contains("H264") {
            options.insert(.init(key: .H264EntropyMode, value: kVTH264EntropyMode_CABAC))
        }
        return options
    }

    func makeEncoderSpecification() -> CFDictionary? {
        if isLowLatencyRateControlEnabled {
            return [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true as CFBoolean] as CFDictionary
        }
        return nil
    }
}
