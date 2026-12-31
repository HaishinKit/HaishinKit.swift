#!/usr/bin/env ruby
# Run through scripts/with_xcode.rb. Tests the actual sample models without device input.
require 'fileutils'
require 'json'
require 'tmpdir'
root = File.expand_path('../..', __dir__)
project = File.read(File.join(root, 'Examples/Examples.xcodeproj/project.pbxproj'))
mcp_revision = project[/repositoryURL = "https:\/\/github\.com\/HaishinKit\/MCPHaishinKit\.git"; requirement = \{kind = revision; revision = ([a-f0-9]{40});/, 1]
abort 'The sample must pin an MCPHaishinKit revision.' unless mcp_revision
lottie_revision = project[/repositoryURL = "https:\/\/github\.com\/HaishinKit\/LottieScreenObjects\.git"; requirement = \{kind = revision; revision = ([a-f0-9]{40});/, 1]
abort 'The sample must pin a LottieScreenObjects revision.' unless lottie_revision
pag_enabled = ENV['HAISHINKIT_PAG_MODEL_TESTS'] == '1'
pag_package = ENV.fetch('PAG_SCREEN_OBJECTS_PACKAGE_DIR') { ENV.fetch('PAG_HAISHINKIT_PACKAGE_DIR', File.expand_path('../PAGScreenObjects', root)) }
abort 'PAGScreenObjects checkout is missing; set PAG_SCREEN_OBJECTS_PACKAGE_DIR.' if pag_enabled && !File.file?(File.join(pag_package, 'Package.swift'))
Dir.mktmpdir('haishinkit-macos-mcp-models-') do |directory|
  sources = File.join(directory, 'Tests', 'Models')
  FileUtils.mkdir_p(sources)
  %w[PublishViewModel.swift SceneEditorModel.swift SceneFile.swift ScreenCaptureSource.swift MacCaptureCoordinator.swift MacMicrophoneCapture.swift MacCaptureDevices.swift MacRecordingController.swift PreviewController.swift PublishTelemetry.swift].each do |name|
    FileUtils.cp(File.join(root, 'Examples/macOS', name), sources)
  end
  %w[ExampleTestSignal.swift SampleLottie.swift SampleCodecs.swift Preference.swift].each { |name| FileUtils.cp(File.join(root, 'Examples', name), sources) }
  FileUtils.cp(File.join(root, 'Examples/iOS/PreferenceViewModel.swift'), sources)
  FileUtils.cp(File.join(root, 'Examples/iOS/VisualEffect.swift'), sources)
  capture = File.join(sources, 'ScreenCaptureSource.swift')
  File.write(capture, File.read(capture).split('struct ScreenSourceControls: View').first)
  if pag_enabled
    shared = File.read(File.join(root, 'Examples/ScreenObjectEditingPreview.swift'))
    # Only enable the platform-independent PAG controller on macOS for deterministic testing.
    # UIKit/App foreground notifications remain iOS-only in the actual module.
    shared = shared.gsub('#if canImport(PAGScreenObjects) && os(iOS)', '#if canImport(PAGScreenObjects)')
    shared.sub!('let data = try await Task.detached { try SamplePAGFile.read(url) }.value', 'let data = try await Task.detached { await PagPreviewTestHooks.beforeRead(); return try SamplePAGFile.read(url) }.value') || abort('PAG read seam changed')
    shared.sub!('await old?.close()', 'if let old { await PagPreviewTestHooks.beforeRelease(); await old.close() }') || abort('Preview release seam changed')
    shared << <<~SWIFT
      @ScreenActor final class PagPreviewTestController {
          private let editor: PreviewSceneEditor
          init(mixer: MediaMixer) { editor = PreviewSceneEditor(mixer: mixer) }
          func load(_ url: URL, replacing id: String? = nil, at position: CGPoint = .zero) async throws -> String { try await editor.addPAG(url, at: position, replacing: id, onError: { _ in }) }
          func remove(_ id: String) async { await editor.remove(id: id) }
          func clear() async { await editor.clearPAG() }
          func active(_ value: Bool) { editor.setPAGActive(value) }
      }
    SWIFT
    File.write(File.join(sources, 'PAGPreview.swift'), shared)
    FileUtils.cp(File.join(__dir__, 'MacPagPreviewTests.swift'), sources)
    FileUtils.cp(File.join(pag_package, 'Tests/PAGActivityOutput.swift'), sources)
    FileUtils.cp(File.join(__dir__, 'MacPagModelTests.swift'), sources)
    scene = File.join(sources, 'SceneEditorModel.swift')
    text = File.read(scene)
    # Suspend native cleanup deterministically; the actual scene commit code is unchanged.
    text.sub!('await obsoletePAG?.close()', 'if let obsoletePAG { await PagSceneTestHooks.beforeRelease(); await obsoletePAG.close() }') || abort('PAG release seam changed')
    text.sub!('await old?.close()', 'if let old { await PagSceneTestHooks.beforeRelease(); await old.close() }') || abort('PAG replacement seam changed')
    text << "\nextension SceneEditorModel { func stopPAGTestPolling() { refreshTask?.cancel(); refreshTask = nil } }\n"
    File.write(scene, text)
  end
  FileUtils.cp(File.join(__dir__, 'MacMcpModelTests.swift'), sources)

  enums = File.read(File.join(root, 'Examples/macOS/PublishView.swift')).split('struct PublishView: View').first
  File.write(File.join(sources, 'SourceEnums.swift'), enums)
  model = File.join(sources, 'PublishViewModel.swift')
  text = File.read(model)
  # Replace only device activation and introduce deterministic suspension at actor boundaries.
  # Source ownership, lifecycle, recording and scene code remain the actual sample implementation.
  text.sub!('lazy var sceneEditor = SceneEditorModel(mixer: mixer)', 'lazy var sceneEditor = SampleMcpModelHooks.makeEditor(mixer)') || abort('Editor seam changed')
  text.sub!(/captureIssue = await MacCaptureCoordinator.shared.activate\([^\n]+\)/, 'captureIssue = await SampleMcpModelHooks.activateCamera()') || abort('Camera seam changed')
  text.sub!('do { try await recorder.startRecording(url, settings:', 'do { await SampleMcpModelHooks.beforeRecording(); try await recorder.startRecording(url, settings:') || abort('Recorder seam changed')
  text.sub!('captureIssue = await MacCaptureCoordinator.shared.updateInputs(', 'await SampleMcpModelHooks.beforeInputConfiguration(); captureIssue = await MacCaptureCoordinator.shared.updateInputs(') || abort('Input configuration seam changed')
  text.sub!('let size = await mixer.screen.size', 'await SampleMcpModelHooks.beforePreviewCanvas(); let size = await mixer.screen.size') || abort('Preview canvas seam changed')
  text << <<~SWIFT
    extension PublishViewModel {
        func makeTestSession(endpoint: URL) async -> Bool {
            do {
                try await makeSession(destinations[0], endpoint: endpoint, encoding: destinations[0].encoding)
                return true
            } catch { await closeDestination(destinations[0]); return false }
        }
        func testedSettings(_ destination: PublishDestination) async -> (AudioCodecSettings, VideoCodecSettings)? {
            guard let stream = await destination.session?.stream else { return nil }
            return await (stream.audioSettings, stream.videoSettings)
        }
        func installTestSession(_ session: any StreamSession, in destination: PublishDestination) async {
            destination.session = session
            destination.state = .open
            await mixer.addOutput(session.stream)
        }
        var testedRunning: Bool { sourceIsRunning }
        var testedAudioSettings: AudioCodecSettings? { get async { guard let session = destinations[0].session else { return nil }; return await session.stream.audioSettings } }
        var testedVideoSettings: VideoCodecSettings? { get async { guard let session = destinations[0].session else { return nil }; return await session.stream.videoSettings } }
        var testedExpectedMedias: Set<AVMediaType>? { get async { guard let stream = await destinations[0].session?.stream as? SRTStream else { return nil }; return await stream.expectedMedias } }
        var testedRecorderRunning: Bool { get async { await recorder.isRecording } }
        func awaitTestedShutdown() async { await shutdownTask?.value }
        func holdTestedShutdown() { shutdownTask = Task { await SampleMcpModelHooks.holdShutdown() } }
        func setTestedAudioTracks(_ tracks: Set<UInt8>) { configuredAudioTracks = tracks }
        func awaitTestedInputs() async { await inputConfigurationTask?.value }
    }
  SWIFT
  File.write(model, text)
  File.write(File.join(directory, 'Package.swift'), <<~SWIFT)
    // swift-tools-version:6.2
    import PackageDescription
    let package = Package(name: "MacMcpModels", platforms: [.macOS(.v14)], dependencies: [
        #{pag_enabled ? ".package(name: \"PAGScreenObjects\", path: #{JSON.generate(File.expand_path(pag_package))})," : ""}
        .package(name: "HaishinKit", path: #{JSON.generate(root)}),
        .package(url: "https://github.com/HaishinKit/MCPHaishinKit.git", revision: #{JSON.generate(mcp_revision)}),
        .package(url: "https://github.com/HaishinKit/LottieScreenObjects.git", revision: #{JSON.generate(lottie_revision)})
    ], targets: [.testTarget(name: "Models", dependencies: [
        #{pag_enabled ? '.product(name: "PAGScreenObjects", package: "PAGScreenObjects"),' : ""}
        .product(name: "HaishinKit", package: "HaishinKit"),
        .product(name: "SRTHaishinKit", package: "HaishinKit"),
        .product(name: "RTMPHaishinKit", package: "HaishinKit"),
        .product(name: "RTCHaishinKit", package: "HaishinKit"),
        .product(name: "LottieScreenObjects", package: "LottieScreenObjects"),
        .product(name: "VPXHaishinKit", package: "HaishinKit"),
        .product(name: "AOMHaishinKit", package: "HaishinKit"),
        .product(name: "MCPHaishinKit", package: "MCPHaishinKit")
    ])], swiftLanguageModes: [.v5])
  SWIFT
  arguments = ENV['HAISHINKIT_MODEL_BUILD_PATH'] ? ['--scratch-path', ENV.fetch('HAISHINKIT_MODEL_BUILD_PATH')] : []
  # Individual suites are serialized, but the process-wide recording shutdown test
  # can also stop recorders owned by other suites. Run the suites serially.
  Dir.chdir(directory) { abort 'macOS MCP model regression tests failed.' unless system('swift', 'test', '--no-parallel', *arguments) }
end
