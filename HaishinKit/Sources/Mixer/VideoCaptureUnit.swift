import AVFoundation
import CoreImage

final class VideoCaptureUnit: CaptureUnit {
    enum Error: Swift.Error {
        case multiCamNotSupported
    }

    var lockQueue: DispatchQueue { input.queue }
    private(set) var isSuspended = false

    #if os(iOS) || os(tvOS) || os(macOS)
    var isTorchEnabled = false {
        didSet {
            guard #available(tvOS 17.0, *) else {
                return
            }
            setTorchMode(isTorchEnabled ? .on : .off)
        }
    }
    #endif

    @available(tvOS 17.0, *)
    var hasDevice: Bool {
        !devices.lazy.filter { $0.value.device != nil }.isEmpty
    }

    #if os(iOS) || os(macOS)
    var videoOrientation: AVCaptureVideoOrientation = .portrait {
        didSet {
            guard videoOrientation != oldValue else {
                return
            }
            session.configuration { _ in
                for capture in devices.values {
                    capture.videoOrientation = videoOrientation
                }
            }
        }
    }
    #endif

    var dynamicRangeMode: DynamicRangeMode = .sdr {
        didSet {
            guard dynamicRangeMode != oldValue, #available(tvOS 17.0, *) else {
                return
            }
            try? session.configuration { _ in
                for capture in devices.values {
                    try capture.setDynamicRangeMode(dynamicRangeMode)
                }
            }
        }
    }

    #if os(tvOS)
    private var _devices: [UInt8: Any] = [:]
    @available(tvOS 17.0, *)
    var devices: [UInt8: VideoDeviceUnit] {
        get {
            _devices as! [UInt8: VideoDeviceUnit]
        }
        set {
            _devices = newValue
        }
    }
    #elseif os(iOS) || os(macOS) || os(visionOS)
    var devices: [UInt8: VideoDeviceUnit] = [:]
    #endif

    private let session: (any CaptureSessionConvertible)
    private let input: VideoMixer
    private var captureCounters: [UInt8: CaptureStatisticsCounter] = [:]
    private var captureGeneration: Int64 = streamMonotonicTime()
    private var captureBaseline: (completed: Int64, time: Int64, generation: Int64)?

    func getCaptureStatistics(resetInterval: Bool) -> StreamCaptureStatistics? {
        guard !captureCounters.isEmpty else { captureBaseline = nil; return nil }
        let values = captureCounters.values.map(\.snapshot)
        let completed = values.reduce(0) { $0 + $1.completed }
        let failed = values.reduce(0) { $0 + $1.failed }
        let now = streamMonotonicTime()
        var rate: Double?
        if let previous = captureBaseline, previous.generation == captureGeneration,
           completed >= previous.completed, now > previous.time {
            rate = Double(completed - previous.completed) * 1_000_000_000 / Double(now - previous.time)
        }
        if captureBaseline?.generation != captureGeneration || resetInterval { captureBaseline = (completed, now, captureGeneration) }
        return .init(generation: captureGeneration, completedRequests: completed, failedRequests: failed, completedRequestsPerSecond: rate)
    }

    init(_ session: some CaptureSessionConvertible, input: VideoMixer) {
        self.session = session
        self.input = input
    }

    @available(tvOS 17.0, *)
    func attachVideo(_ track: UInt8, device: AVCaptureDevice?, configuration: VideoDeviceConfigurationBlock?) throws {
        try session.configuration { _ in
            session.detachCapture(devices[track])
            input.reset(track)
            captureCounters[track] = nil
            captureGeneration += 1
            devices[track] = nil
            if let device {
                if hasDevice && session.isMultiCamSessionEnabled == false {
                    throw Error.multiCamNotSupported
                }
                let capture = try VideoDeviceUnit(track, device: device)
                try? capture.setDynamicRangeMode(dynamicRangeMode)
                #if os(iOS) || os(macOS)
                capture.videoOrientation = videoOrientation
                #endif
                capture.setSampleBufferDelegate(self)
                try? configuration?(capture)
                session.attachCapture(capture)
                capture.apply()
                devices[track] = capture
            }
        }
    }

    #if os(iOS) || os(tvOS) || os(macOS)
    @available(tvOS 17.0, *)
    func setTorchMode(_ torchMode: AVCaptureDevice.TorchMode) {
        for capture in devices.values {
            capture.setTorchMode(torchMode)
        }
    }
    #endif

    @available(tvOS 17.0, *)
    func makeDataOutput(_ track: UInt8) -> VideoCaptureUnitDataOutput {
        let counter = CaptureStatisticsCounter()
        captureCounters[track] = counter
        captureGeneration += 1
        return .init(track: track, videoMixer: input, counter: counter)
    }

    @available(tvOS 17.0, *)
    func suspend() {
        guard !isSuspended else {
            return
        }
        for capture in devices.values {
            session.detachCapture(capture)
        }
        isSuspended = true
    }

    @available(tvOS 17.0, *)
    func resume() {
        guard isSuspended else {
            return
        }
        for capture in devices.values {
            session.attachCapture(capture)
        }
        isSuspended = false
    }
}
