import AppKit
@preconcurrency import AVFoundation
import Foundation
import HaishinKit
import RTCHaishinKit
@preconcurrency import ScreenCaptureKit
import Testing

struct ModelTestLogger: Sendable { func error<T>(_ value: T) {} }
let logger = ModelTestLogger()

@MainActor enum SampleMcpModelHooks {
    static var root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static var defaults = UserDefaults(suiteName: UUID().uuidString)!
    static var cameraWaiting = false, recordWaiting = false, shutdownWaiting = false
    static var holdCamera = false, holdRecord = false, holdStop = false
    static var camera: CheckedContinuation<Void,Never>?, record: CheckedContinuation<Void,Never>?, shutdown: CheckedContinuation<Void,Never>?
    static func makeEditor(_ mixer: MediaMixer) -> SceneEditorModel {
        SceneEditorModel(mixer:mixer,defaults:defaults,sceneDirectory:root.appendingPathComponent("Scenes"),mediaDirectory:root.appendingPathComponent("Media"))
    }
    static func activateCamera() async -> String? {
        if holdCamera { cameraWaiting = true; await withCheckedContinuation { camera = $0 }; cameraWaiting = false }
        return nil
    }
    static func beforeRecording() async {
        if holdRecord { recordWaiting = true; await withCheckedContinuation { record = $0 }; recordWaiting = false }
    }
    static func holdShutdown() async {
        if holdStop { shutdownWaiting = true; await withCheckedContinuation { shutdown = $0 }; shutdownWaiting = false }
    }
    static func wait(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<500 { if predicate() { return }; try await Task.sleep(for:.milliseconds(10)) }
        throw CocoaError(.coderInvalidValue)
    }
}

@Suite(.serialized) @MainActor struct MacMcpModelTests {
    @Test func queryCompositionDoesNotSavePreferences() {
        for scheme in ["rtmp","rtmps"] {
            #expect(PreferenceViewModel.makeURL(uri:"\(scheme)://localhost/live?token=t",streamName:"camera?quality=hd")?.absoluteString == "\(scheme)://localhost/live/camera?token=t&quality=hd")
        }
    }
    @Test func sceneSurvivesInterruptedReturnFromSignal() async throws {
        _ = NSApplication.shared
        let model = PublishViewModel(), preference = PreferenceViewModel()
        await model.sceneEditor.start()
        model.sceneEditor.addLayer(.text)
        await model.sceneEditor.waitForOperation()
        let expected = model.sceneEditor.scene.layers.map(\.id)
        #expect(!expected.isEmpty)
        try await model.setSource(.testSignal,preference:preference)
        SampleMcpModelHooks.holdCamera = true
        let change = Task { try await model.setSource(.camera,preference:preference) }
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.cameraWaiting }
        model.stopRunning()
        SampleMcpModelHooks.camera?.resume(); SampleMcpModelHooks.camera = nil
        _ = try? await change.value
        await model.awaitTestedShutdown()
        #expect(model.sceneEditor.scene.layers.map(\.id) == expected)
        #expect(!model.testedRunning)
        SampleMcpModelHooks.holdCamera = false
        try? FileManager.default.removeItem(at:SampleMcpModelHooks.root)
    }
    @Test func leavingDuringSourceShutdownCannotRestart() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        SampleMcpModelHooks.holdStop = true
        model.holdTestedShutdown()
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.shutdownWaiting }
        let change = Task { try await model.setSource(.testSignal,preference:preference) }
        try await Task.sleep(for:.milliseconds(20))
        model.stopRunning()
        SampleMcpModelHooks.shutdown?.resume(); SampleMcpModelHooks.shutdown = nil
        _ = try? await change.value
        await model.awaitTestedShutdown()
        #expect(model.source == .camera)
        #expect(!model.testedRunning)
        SampleMcpModelHooks.holdStop = false
    }
    @Test func leavingDuringRecordingStartRollsBackRecorder() async throws {
        let model = PublishViewModel(), preference = PreferenceViewModel()
        try await model.setSource(.testSignal,preference:preference)
        SampleMcpModelHooks.holdRecord = true
        let start = Task { try await model.recordSignal(start:true) }
        try await SampleMcpModelHooks.wait { SampleMcpModelHooks.recordWaiting }
        model.stopRunning()
        SampleMcpModelHooks.record?.resume(); SampleMcpModelHooks.record = nil
        _ = try? await start.value
        await model.awaitTestedShutdown()
        #expect(!model.isRecordingSignal)
        #expect(await !model.testedRecorderRunning)
        #expect(!model.testedRunning)
        SampleMcpModelHooks.holdRecord = false
    }
    @Test func testSignalUsesIndependentStereoChannelsForWHIP() async throws {
        await StreamSessionBuilderFactory.shared.register(HTTPSessionFactory())
        let model = PublishViewModel(), preference = PreferenceViewModel()
        let previous = preference.audioFormat
        defer { preference.audioFormat = previous }
        preference.audioFormat = .opus
        model.prepareMcpTestSource()
        #expect(await model.makeSession(preference,endpoint:URL(string:"http://127.0.0.1:1/unused/whip")))
        let settings = await model.testedAudioSettings
        #expect(settings?.channelMap == [0,1])
        #expect(settings?.downmix == false)
        model.stopRunning()
        await model.awaitTestedShutdown()
    }

}

@Suite(.serialized) @MainActor struct MacRecordingTests {
    @Test func cancelledStartDoesNotLeaveRecordingActive() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = MacRecordingController(directory: directory)
        recording.start(mixer: MediaMixer(), size: CGSize(width: 320, height: 180), audio: false, dynamicRange: .sdr)
        await recording.finish()
        #expect(!recording.isActive)
        #expect(recording.latestFile == nil)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty) ?? true)
    }

    @Test func recordingWithoutFramesReportsFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recording = MacRecordingController(directory: directory)
        recording.start(mixer: MediaMixer(), size: CGSize(width: 320, height: 180), audio: false, dynamicRange: .sdr)
        try await SampleMcpModelHooks.wait { recording.state == .recording }
        await recording.finish()
        #expect(!recording.isActive)
        #expect(recording.latestFile == nil)
        #expect(recording.issue != nil)
    }

    @Test func recordsCanvasAndStereoAudioThenVideoOnly() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let mixer = MediaMixer(multiTrackAudioMixingEnabled: true)
        var video = await mixer.videoMixerSettings; video.mode = .offscreen
        await mixer.setVideoMixerSettings(video)
        await mixer.setAudioMixerSettings(.init(sampleRate: 48_000, channels: 2))
        let screen = await mixer.screen
        await Task { @ScreenActor in
            screen.size = CGSize(width: 320, height: 180)
            let object = TestSignalScreenObject(); object.size = screen.size
            try? screen.addChild(object)
        }.value
        await mixer.startRunning()
        let signal = ExampleTestSignal()
        try signal.start(mixer: mixer)
        // A second, independently clocked mono input exercises resampling and actual summation.
        let secondInput = Task {
            let format = AVAudioFormat(standardFormatWithSampleRate: 96_000, channels: 1)!
            let start = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            let clock = ContinuousClock()
            let started = clock.now
            var frame: Int64 = 0
            while !Task.isCancelled {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960)!
                buffer.frameLength = 960
                for index in 0..<960 {
                    buffer.floatChannelData![0][index] = Float(sin(2 * .pi * 1320 * Double(frame * 960 + Int64(index)) / 96_000) * 0.08)
                }
                await mixer.append(buffer, when: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: start + Double(frame) / 100), sampleTime: frame * 960, atRate: 96_000), track: 3)
                frame += 1
                do { try await clock.sleep(until: started.advanced(by: .milliseconds(frame * 10))) } catch { return }
            }
        }
        defer { secondInput.cancel() }
        let recording = MacRecordingController(directory: directory)
        var previous: URL?
        for audio in [true, false] {
            recording.start(mixer: mixer, size: CGSize(width: 320, height: 180), audio: audio, dynamicRange: .sdr)
            try await SampleMcpModelHooks.wait { recording.state == .recording }
            try await Task.sleep(for: .seconds(2))
            if audio {
                await MacRecordingController.finishActiveRecordings()
            } else {
                signal.stop()
                await mixer.stopRunning()
                try await SampleMcpModelHooks.wait { !recording.isActive }
            }
            let url = try #require(recording.latestFile)
            #expect(url != previous)
            #expect((recording.issue == nil) == audio)
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try #require(tracks.first)
            #expect(try await track.load(.naturalSize) == CGSize(width: 320, height: 180))
            let formats = try await track.load(.formatDescriptions)
            #expect(formats.first.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_H264)
            let videoReader = try AVAssetReader(asset: asset)
            let decodedVideo = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            videoReader.add(decodedVideo); #expect(videoReader.startReading())
            var firstImage: Data?; var moving = false
            while let sample = decodedVideo.copyNextSampleBuffer(), let image = sample.imageBuffer {
                CVPixelBufferLockBaseAddress(image, .readOnly)
                let pixels = Data(bytes: CVPixelBufferGetBaseAddress(image)!, count: CVPixelBufferGetBytesPerRow(image) * CVPixelBufferGetHeight(image))
                CVPixelBufferUnlockBaseAddress(image, .readOnly)
                if let firstImage, firstImage != pixels { moving = true; break }
                firstImage = pixels
            }
            #expect(moving)
            videoReader.cancelReading()
            let audios = try await asset.loadTracks(withMediaType: .audio)
            #expect(audios.isEmpty == !audio)
            if let audioTrack = audios.first {
                let descriptions = try await audioTrack.load(.formatDescriptions)
                let audioDescription = try #require(descriptions.first)
                let format = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(audioDescription)).pointee
                #expect(format.mSampleRate == 48_000 && format.mChannelsPerFrame == 2)
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false
                ])
                reader.add(output); #expect(reader.startReading())
                var power: Double = 0; var samples = 0
                var sine: Double = 0; var cosine: Double = 0; var frames = 0
                var secondToneAmplitude: Double = 0
                while let sample = output.copyNextSampleBuffer(), let block = sample.dataBuffer {
                    let length = CMBlockBufferGetDataLength(block)
                    var values = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
                    _ = values.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
                    power += values.reduce(0) { $0 + Double($1 * $1) }; samples += values.count
                    for index in stride(from: 0, to: values.count, by: 2) {
                        let phase = 2 * Double.pi * 1320 * Double(frames) / 48_000
                        sine += Double(values[index]) * sin(phase)
                        cosine += Double(values[index]) * cos(phase)
                        frames += 1
                        if frames == 4800 {
                            secondToneAmplitude = max(secondToneAmplitude, 2 * hypot(sine, cosine) / Double(frames))
                            frames = 0; sine = 0; cosine = 0
                        }
                    }
                }
                #expect(samples > 0 && power / Double(max(1, samples)) > 0.00001)
                #expect(secondToneAmplitude > 0.01)
            }
            previous = url
        }
        signal.stop()
        await mixer.stopRunning()
    }

    @Test func deviceChoicesSurviveReopeningWithoutImplicitFallback() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let devices = MacCaptureDevices(defaults: defaults)
        devices.selectAudio("disconnected-usb-audio"); devices.selectVideo("disconnected-usb-video")
        devices.addInput(.video); devices.addInput(.audio)
        devices.setAdditional([.init(id: 1, deviceID: "second-camera"), .init(id: 3, deviceID: "third-camera")], type: .video)
        devices.setAdditional([.init(id: 2, deviceID: "second-microphone")], type: .audio)
        let restored = MacCaptureDevices(defaults: defaults)
        #expect(restored.audioID == "disconnected-usb-audio")
        #expect(restored.videoID == "disconnected-usb-video")
        #expect(restored.videoInputs.map(\.id) == [0, 1, 3])
        #expect(restored.audioInputs.map(\.id) == [0, 2])
        #expect(restored.additionalAudios.first?.deviceID == "second-microphone")
        var layer = StudioLayer(kind: .input, name: "Camera 3")
        layer.captureTrack = 3
        let node = try? SceneSnapshotCodec.node(layer)
        #expect(node?.elements["track"] == "3")
        layer.snapshotData = node.flatMap { try? SceneSnapshotCodec.encode($0) }; layer.inputTrack = nil
        #expect(layer.captureTrack == 3)
        #expect(MacCaptureDevices.resolve(MacCaptureDevices.none, type: .audio) == nil)
        restored.selectAudio(MacCaptureDevices.none)
        #expect(!defaults.bool(forKey: "macos.capture.microphoneEnabled"))
    }
}

@MainActor private final class FakeScreenSharingSession: ScreenSharingSession {
    var stream: SCStream? { nil }
    let frames: AsyncStream<CMSampleBuffer>
    let continuation: AsyncStream<CMSampleBuffer>.Continuation
    var didStop: ((Error) -> Void)?
    var starts = 0, stops = 0, changes = 0
    var rates: [Int] = []
    var holdStart = false
    var started: CheckedContinuation<Void, Never>?
    var fails = false
    init() { let channel = AsyncStream<CMSampleBuffer>.makeStream(); frames = channel.stream; continuation = channel.continuation }
    func start() async throws {
        starts += 1
        if holdStart { await withCheckedContinuation { started = $0 } }
        if fails { throw CocoaError(.fileReadUnknown) }
    }
    func update(_ filter: SCContentFilter) async throws { changes += 1 }
    func setFrameRate(_ value: Int) async throws { rates.append(value) }
    func stop() async throws { stops += 1; continuation.finish() }
}

@Suite(.serialized) @MainActor struct MacScreenSharingTests {
    @Test func independentTracksUpdateAndStopSeparately() async throws {
        var sessions: [FakeScreenSharingSession] = []
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in
            let session = FakeScreenSharingSession(); sessions.append(session); return session
        }
        source.reservedTracks = [0, 1, 3]
        await source.add(SCContentFilter()); await source.add(SCContentFilter())
        #expect(source.sharings.map(\.track) == [2, 4])
        let first = source.sharings[0].id, second = source.sharings[1].id
        await source.change(id: second, filter: SCContentFilter())
        #expect(sessions[0].changes == 0 && sessions[1].changes == 1)
        source.setFrameRate(60)
        try await SampleMcpModelHooks.wait { sessions.allSatisfy { $0.rates == [60] } }
        await source.stop(id: first)
        #expect(sessions[0].stops == 1 && sessions[1].stops == 0)
        #expect(source.sharings.map(\.id) == [second])
        await source.stop()
        #expect(sessions[1].stops == 1 && !source.isCapturing)
    }

    @Test func stoppingPendingStartCannotReviveItOrReuseItsTrack() async throws {
        let pending = FakeScreenSharingSession(); pending.holdStart = true
        var count = 0
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in
            count += 1; return count == 1 ? pending : FakeScreenSharingSession()
        }
        let adding = Task { await source.add(SCContentFilter()) }
        try await SampleMcpModelHooks.wait { pending.started != nil }
        let id = source.sharings[0].id
        let change = Task { await source.change(id: id, filter: SCContentFilter()) }
        await Task.yield()
        let stop = Task { await source.stop(id: id) }
        try await SampleMcpModelHooks.wait { source.sharings.isEmpty }
        await source.add(SCContentFilter())
        #expect(source.sharings.map(\.track) == [2])
        pending.started?.resume(); pending.started = nil
        await adding.value; await stop.value
        await change.value
        #expect(pending.stops == 1)
        #expect(pending.changes == 0)
        #expect(source.sharings.map(\.track) == [2])
        await source.stop()
    }

    @Test func oneFailedCaptureDoesNotStopTheOthers() async throws {
        let first = FakeScreenSharingSession(), failed = FakeScreenSharingSession()
        failed.fails = true
        var count = 0
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in count += 1; return count == 1 ? first : failed }
        await source.add(SCContentFilter()); await source.add(SCContentFilter())
        #expect(source.sharings.count == 1 && source.isCapturing)
        #expect(first.stops == 0 && failed.stops == 1 && source.errorMessage != nil)
        first.didStop?(CocoaError(.fileReadUnknown))
        try await SampleMcpModelHooks.wait { !source.isCapturing && first.stops == 1 }
        await source.stop()
    }

    @Test func shutdownAwaitsStartsAndRejectsLateSelections() async throws {
        let session = FakeScreenSharingSession(); session.holdStart = true
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in session }
        let adding = Task { await source.add(SCContentFilter()) }
        try await SampleMcpModelHooks.wait { session.started != nil }
        let stop = Task { await source.stop() }
        try await SampleMcpModelHooks.wait { source.isBusy && source.sharings.isEmpty }
        let secondStop = Task { await source.stop() }
        await source.add(SCContentFilter())
        #expect(source.sharings.isEmpty)
        session.started?.resume(); session.started = nil
        await adding.value; await stop.value; await secondStop.value
        #expect(!source.isBusy && !source.isCapturing && session.stops == 1)
        await source.add(SCContentFilter())
        #expect(source.sharings.isEmpty)
    }

    @Test func cameraAllocationAvoidsSharingTracks() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let devices = MacCaptureDevices(defaults: defaults)
        devices.addInput(.video, excluding: [1, 2, 4])
        #expect(devices.additionalVideos.map(\.id) == [3])
    }

    @Test func shutdownWaitsForAnIndividualStopAlreadyInProgress() async throws {
        let session = FakeScreenSharingSession(); session.holdStart = true
        let source = ScreenCaptureSource(mixer: MediaMixer()) { _, _ in session }
        let adding = Task { await source.add(SCContentFilter()) }
        try await SampleMcpModelHooks.wait { session.started != nil }
        let id = source.sharings[0].id
        let individualStop = Task { await source.stop(id: id) }
        try await SampleMcpModelHooks.wait { source.sharings.isEmpty }
        let allStop = Task { await source.stop() }
        try await SampleMcpModelHooks.wait { source.isBusy }
        #expect(source.trackIDs == [1])
        session.started?.resume(); session.started = nil
        await adding.value; await individualStop.value; await allStop.value
        #expect(session.stops == 1 && source.trackIDs.isEmpty && !source.isBusy)
    }
}
