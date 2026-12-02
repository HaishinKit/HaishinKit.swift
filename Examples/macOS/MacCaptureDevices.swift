import AVFoundation
import Foundation

/// Stable capture identifiers are kept separate: USB video and audio are not assumed to share an ID.
@MainActor
final class MacCaptureDevices: ObservableObject {
    struct Device: Identifiable, Equatable { let id: String; let name: String }
    nonisolated static let none = "none"
    @Published private(set) var videos: [Device] = []
    @Published private(set) var audios: [Device] = []
    @Published private(set) var revision = 0
    @Published private(set) var videoID: String
    @Published private(set) var audioID: String
    @Published var monitorAudio = false
    @Published private(set) var audioAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        videoID = defaults.string(forKey: "macos.capture.videoDeviceID") ?? ""
        audioID = defaults.bool(forKey: "macos.capture.microphoneEnabled") ? defaults.string(forKey: "macos.capture.audioDeviceID") ?? "" : Self.none
    }

    func start() {
        videoID = defaults.string(forKey: "macos.capture.videoDeviceID") ?? ""
        audioID = defaults.bool(forKey: "macos.capture.microphoneEnabled") ? defaults.string(forKey: "macos.capture.audioDeviceID") ?? "" : Self.none
        guard observers.isEmpty else { refresh(); return }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            })
        }
        refresh()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        monitorAudio = false
    }

    func selectVideo(_ id: String) {
        videoID = id
        defaults.set(id, forKey: "macos.capture.videoDeviceID")
        revision += 1
    }

    func selectAudio(_ id: String) {
        audioID = id
        defaults.set(id != Self.none, forKey: "macos.capture.microphoneEnabled")
        if id != Self.none { defaults.set(id, forKey: "macos.capture.audioDeviceID") }
        revision += 1
    }

    func refresh() {
        audioAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let video = Self.discover(.video).map { Device(id: $0.uniqueID, name: $0.localizedName) }
        let audio = Self.discover(.audio).map { Device(id: $0.uniqueID, name: $0.localizedName) }
        if videos != video || audios != audio { videos = video; audios = audio; revision += 1 }
    }

    nonisolated static func discover(_ type: AVMediaType) -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: type == .video ? [.builtInWideAngleCamera, .external] : [.microphone, .external], mediaType: type, position: .unspecified).devices
    }

    nonisolated static func resolve(_ id: String, type: AVMediaType) -> AVCaptureDevice? {
        if id == none { return nil }
        if id.isEmpty { return AVCaptureDevice.default(for: type) }
        return discover(type).first { $0.uniqueID == id && $0.isConnected }
    }
}
