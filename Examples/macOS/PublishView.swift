import AVFoundation
import HaishinKit
import SwiftUI

enum FPS: String, CaseIterable, Identifiable {
    case fps15 = "15"
    case fps30 = "30"
    case fps60 = "60"

    var frameRate: Float64 {
        switch self {
        case .fps15:
            return 15
        case .fps30:
            return 30
        case .fps60:
            return 60
        }
    }

    var id: Self { self }
}

enum VideoEffectItem: String, CaseIterable, Identifiable, Sendable {
    case none
    case monochrome

    var id: Self { self }

    func makeVideoEffect() -> VideoEffect? {
        switch self {
        case .none:
            return nil
        case .monochrome:
            return MonochromeEffect()
        }
    }
}

struct PublishView: View {
    @Binding var sceneOpenRequest: SceneOpenRequest?

    @MainActor init(sceneOpenRequest: Binding<SceneOpenRequest?> = .constant(nil), model: PublishViewModel) {
        self.model = model
        _recording = ObservedObject(wrappedValue: model.recording)
        _captureDevices = ObservedObject(wrappedValue: model.captureDevices)
        _sceneOpenRequest = sceneOpenRequest
    }
    @EnvironmentObject private var preference: PreferenceViewModel
    @ObservedObject var model: PublishViewModel
    @ObservedObject private var recording: MacRecordingController
    @ObservedObject private var captureDevices: MacCaptureDevices

    private enum Panel: String, CaseIterable, Identifiable {
        case broadcast, inputs, edit, recording
        var id: Self { self }
        var title: String {
            switch self {
            case .broadcast: String(localized: "Publish")
            case .inputs: String(localized: "Inputs")
            case .edit: String(localized: "Edit")
            case .recording: String(localized: "Record")
            }
        }
    }
    @State private var panel: Panel = .broadcast
    @State private var advancedExpanded = false
    @State private var captureExpanded = false
    @State private var canvasExpanded = false
    @State private var includeRecordingAudio = true

    private var locked: Bool { model.hasActiveDestinations || model.isChangingDynamicRange }

    var body: some View {
        HSplitView {
            VSplitView {
                VStack(alignment: .leading, spacing: 16) {
                    Group {
                        if model.source == .testSignal {
                            StudioPreviewSurface(controller: model.preview, renderer: model.preview.renderer)
                                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        } else {
                            StudioEditingPreview(source: model, preview: model.preview, editor: model.sceneEditor)
                        }
                    }
                    .frame(minHeight: 160)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.5)))
                    HStack {
                        PreviewControls(controller: model.preview)
                        Spacer()
                        Group {
                            if model.source == .testSignal { Text(verbatim: "1280 × 720 · 30 fps · SDR") }
                            else { SceneCanvasCaption(editor: model.sceneEditor, frameRate: model.mixerFPS.rawValue) }
                        }.monospacedDigit()
                    }.font(.callout).foregroundStyle(.secondary)
                    Text(String(localized: "Tinted area is outside the video canvas.")).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)
                .frame(minHeight: 230)

                GeometryReader { geometry in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            HStack {
                                Picker("Source", selection: Binding(get: { model.source }, set: { source in
                                    Task { try? await model.setSource(source, preference: preference) }
                                })) {
                                    Text("Capture inputs").tag(PublishViewModel.Source.camera)
                                    Text("Test signal · L440 / R880").tag(PublishViewModel.Source.testSignal)
                                }.disabled(locked || recording.isActive || model.captureIsStarting || model.isRecordingSignal)
                                if model.isRecordingSignal {
                                    Button(String(localized: "Stop signal recording")) { Task { try? await model.recordSignal(start: false) } }
                                }
                            }
                            PublishMetricsPanel(model: model)
                            SceneEditorView(model: model.sceneEditor)
                                .frame(minHeight: 240)
                                .disabled(model.source == .testSignal || recording.isActive)
                        }
                        .frame(minHeight: max(0, geometry.size.height - 8), alignment: .top)
                        .padding(.top, 8)
                    }
                }
                .frame(minHeight: 280)
            }
            .padding(24)
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                Picker(String(localized: "Publish controls"), selection: $panel) {
                    ForEach(Panel.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().padding(16)
                Divider()
                ScrollView {
                    VStack(spacing: 16) {
                        sidebarContents
                    }.padding(20)
                }
                Divider()
                VStack(spacing: 12) {
                    recordingStatus
                    if model.captureIssue != nil, panel != .inputs {
                        Button { panel = .inputs } label: {
                            Label(String(localized: "Check capture inputs"), systemImage: "exclamationmark.triangle")
                        }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
                    }
                    Button(String(localized: "Stop live outputs"), role: .destructive) { model.stopAllPublishing() }
                        .disabled(!model.destinations.contains { $0.state == .open })
                    Text(String(localized: "Each output encodes independently. More outputs increase CPU, GPU, and network use."))
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(20)
            }
            .frame(minWidth: 280, idealWidth: 310, maxWidth: 360)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationTitle(String(localized: "Publish") + " · " + SessionStatus(state: model.overallReadyState, publishing: true).title)
        .onAppear { model.startRunning(preference) }
        .onDisappear { model.stopRunning() }
        .task(id: sceneOpenRequest?.id) {
            if let request = sceneOpenRequest {
                await model.openSceneFileWhenReady(request.url)
                if !Task.isCancelled, sceneOpenRequest?.id == request.id { sceneOpenRequest = nil }
            }
        }
        .onReceive(model.sceneEditor.$selectedObjectID.dropFirst()) { id in
            if id != nil, model.source != .testSignal { panel = .edit }
        }
        .onChange(of: captureDevices.revision) { _, _ in model.updateCaptureInputs(preference) }
        .onChange(of: captureDevices.monitorAudio) { _, _ in model.updateMonitoring() }
        .onChange(of: model.mixerFPS) { _, value in model.setMixerFrameRate(value.frameRate) }
        .onChange(of: model.currentFPS) { _, value in model.setFrameRate(value.frameRate) }
        .onChange(of: model.visualEffectItem) { _, value in model.setVisualEffet(value) }
        .alert(String(localized: "Couldn't publish"), isPresented: $model.isShowError) {
            Button(String(localized: "OK"), role: .cancel) { }
        } message: {
            Text(model.error?.localizedDescription ?? String(localized: "The connection was interrupted. Check your destination and try again."))
        }
    }
@ViewBuilder private var sidebarContents: some View {
    switch panel {
    case .broadcast:
        ForEach(Array(model.destinations.enumerated()), id: \.element.id) { index, destination in
            PublishDestinationCard(publisher: model, destination: destination, number: index + 1)
        }
        Button { model.addDestination() } label: {
            Label(String(localized: "Add output"), systemImage: "plus")
        }.frame(maxWidth: .infinity, alignment: .leading)
        DisclosureGroup(String(localized: "Advanced validation"), isExpanded: $advancedExpanded) {
            VQMetrixPanel(publisher: model).padding(.top, 8)
        }.font(.callout)
    case .inputs:
        PublishCaptureControls(model: model, devices: captureDevices, recording: recording)
        ScreenSourceControls(source: model.screenCapture) { track in
            model.sceneEditor.addLayer(.input, inputTrack: track)
        }.disabled(model.captureIsStarting || model.source == .testSignal || recording.isActive)
        if AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
            Button(String(localized: "Request camera access")) { model.requestCameraAccess(preference) }
                    .disabled(model.captureIsStarting || locked || recording.isActive)
        }
        DisclosureGroup(String(localized: "Capture settings"), isExpanded: $captureExpanded) { captureSettings.padding(.top, 8) }
            .font(.callout)
        if let issue = model.captureIssue {
            Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
        }
    case .edit:
        SceneObjectInspector(model: model.sceneEditor).disabled(model.source == .testSignal)
        DisclosureGroup(String(localized: "Canvas and mixer"), isExpanded: $canvasExpanded) {
            MixerSettingsView(model: model, editor: model.sceneEditor)
                .disabled(recording.isActive || model.source == .testSignal || model.isBusy || model.isChangingDynamicRange || model.captureIsStarting)
                .padding(.top, 8)
        }.font(.callout)
    case .recording:
        PublishRecordingControls(model: model, recording: recording, devices: captureDevices, includeAudio: $includeRecordingAudio)
    }
}

@ViewBuilder private var recordingStatus: some View {
    if recording.isActive || recording.issue != nil {
        Button { panel = .recording } label: {
            HStack {
                Label(recording.issue != nil ? String(localized: "Recording needs attention") : String(localized: "Recording active"), systemImage: recording.issue != nil ? "exclamationmark.triangle" : "record.circle.fill")
                Spacer()
                if let start = recording.startedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Int(max(0, context.date.timeIntervalSince(start)))
                        Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
                    }
                }
                Image(systemName: "chevron.right")
            }.font(.callout)
        }.buttonStyle(.bordered).tint(.red)
    }
}

    private var captureSettings: some View {
        StudioSection(title: String(localized: "Capture"), subtitle: String(localized: "Input frame rate and effects")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "Frame rate")).font(.callout.weight(.medium))
                Picker(String(localized: "Frame rate"), selection: $model.currentFPS) {
                    ForEach(FPS.allCases) { Text("\($0.rawValue) fps").tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
            }
            Picker(String(localized: "Effect"), selection: $model.visualEffectItem) {
                Text(String(localized: "Original")).tag(VideoEffectItem.none)
                Text(String(localized: "Monochrome")).tag(VideoEffectItem.monochrome)
            }
        }.disabled(model.source == .testSignal)
    }

}

private struct PublishDestinationCard: View {
    @ObservedObject var publisher: PublishViewModel
    @ObservedObject var destination: PublishDestination
    let number: Int
    @EnvironmentObject private var preference: PreferenceViewModel
    @State private var encoderExpanded = false

    var body: some View {
        StudioSection(title: String(localized: "Output \(number)"), subtitle: String(localized: "Independent connection and encoder")) {
            HStack {
                SessionStatus(state: destination.state, publishing: true)
                Spacer()
                Button(role: .destructive) { publisher.removeDestination(destination) } label: {
                    Image(systemName: "trash")
                }.accessibilityLabel(String(localized: "Remove output"))
                    .disabled(destination.isActive || publisher.destinations.count == 1)
            }
            Group {
                Text(String(localized: "Server URL")).font(.callout.weight(.medium))
                TextField(String(localized: "Server URL"), text: $destination.server, prompt: Text(verbatim: "rtmp:// · srt:// · https://"))
                    .textFieldStyle(.roundedBorder).disabled(destination.isActive)
                if PublishViewModel.usesStreamKey(destination.server) {
                    Text(String(localized: "Stream name / key")).font(.callout.weight(.medium))
                    SecureField(String(localized: "Stream name or key"), text: $destination.streamKey).textFieldStyle(.roundedBorder).disabled(destination.isActive)
                }
                DisclosureGroup(String(localized: "Encoder"), isExpanded: $encoderExpanded) {
                    encoder.padding(.top, 8).disabled(destination.isActive)
                }
            }
            Text(destination.activeEncodingDescription ?? "\(destination.encoding.resolution.rawValue) · \(destination.encoding.codec.rawValue)")
                .font(.caption).foregroundStyle(.secondary)
            if destination.state == .open {
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(String(localized: "Measured TX")); Spacer(); Text(destination.networkReport.map { "\($0.currentBytesOutPerSecond * 8 / 1000) kbps" } ?? "—") }
                    HStack { Text(String(localized: "Output FPS")); Spacer(); Text(destination.measuredFPS.map(String.init) ?? "—") }
                    HStack { Text(String(localized: "Send queue")); Spacer(); Text(destination.networkReport.map { "\($0.currentQueueBytesOut / 1024) KB" } ?? "—") }
                }.font(.caption).monospacedDigit()
            }
            if destination.state == .connecting {
                Text(String(localized: "Connection attempts cannot always be canceled. Stop this output after it connects, or leave Publish to stop sending media."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let issue = destination.issue ?? publisher.encodingConfigurationIssue(for: destination) {
                Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
            }
            Button {
                if destination.state == .open { publisher.stopPublishing(destination) }
                else { publisher.startPublishing(destination) }
            } label: {
                Label(destination.isActive ? String(localized: "Stop output") : String(localized: "Start output"), systemImage: destination.isActive ? "stop.fill" : "dot.radiowaves.left.and.right")
                    .frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
                .tint(destination.isActive ? .red : .accentColor)
                .disabled(destination.state == .connecting || destination.state == .closing || (!destination.isActive && (!publisher.canStartPublishing || publisher.encodingConfigurationIssue(for: destination) != nil)))
        }
    }

    private var encoder: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(String(localized: "Resolution"), selection: $destination.encoding.resolution) {
                ForEach(OutputResolution.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker(String(localized: "Video codec"), selection: $destination.encoding.codec) {
                ForEach(OutputVideoCodec.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker(String(localized: "Output frame rate"), selection: $destination.encoding.frameRate) {
                ForEach(FPS.allCases) { Text("\($0.rawValue) fps").tag($0) }
            }
            Text(String(localized: "Output FPS is capped by the shared source frame rate."))
                .font(.caption).foregroundStyle(.secondary)
            Stepper(String(localized: "Video: \(destination.encoding.videoBitRate / 1000) kbps"), value: $destination.encoding.videoBitRate, in: 100_000...20_000_000, step: 100_000)
            Stepper(String(localized: "Audio: \(destination.encoding.audioBitRate / 1000) kbps"), value: $destination.encoding.audioBitRate, in: 32_000...320_000, step: 16_000)
            if destination.encoding.codec.softwareCodec != .system {
                Text(destination.encoding.bitRateMode == .constant
                    ? String(localized: "Software encoding uses constant bitrate. VideoToolbox low-latency rate control is off.", table: "CodecSupport")
                    : String(localized: "Software encoding uses average bitrate (Variable is treated as Average). VideoToolbox low-latency rate control is off.", table: "CodecSupport"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(String(localized: "AOM/VPX publishing uses 8-bit SDR over Enhanced RTMP. SRT and WebRTC do not support these formats in this sample. Changes apply to the next connection.", table: "CodecSupport")).font(.caption).foregroundStyle(.secondary)
            }
            if PublishViewModel.usesStreamKey(destination.server) {
                Picker(String(localized: "Audio format"), selection: $destination.encoding.rtmpAudioFormat) {
                    ForEach(PublishEncodingSettings.rtmpAudioFormats, id: \.self) { Text(String(describing: $0).uppercased()).tag($0) }
                }
            }
            Text(String(localized: "SRT uses AAC and H.264/HEVC. WHIP uses Opus and H.264. Use complete SRT caller or WHIP URLs. SRT listener and WHIP authentication are not supported."))
                .font(.caption).foregroundStyle(.secondary)
            Picker(String(localized: "Bitrate mode"), selection: $destination.encoding.bitRateMode) {
                ForEach(preference.bitRateModes, id: \.description) { Text($0.description).tag($0) }
            }
            Toggle(String(localized: "Low latency"), isOn: Binding(get: { destination.encoding.codec.softwareCodec == .system && destination.encoding.lowLatency }, set: { destination.encoding.lowLatency = $0 }))
                .disabled(destination.encoding.codec.softwareCodec != .system)
            Toggle(String(localized: "Hardware encoding"), isOn: Binding(get: { destination.encoding.codec.softwareCodec == .system && destination.encoding.useHardwareEncoder }, set: { destination.encoding.useHardwareEncoder = $0 }))
                .disabled(destination.encoding.codec.softwareCodec != .system)
            Text(String(localized: "Mixer HDR is shared. Each output codec must match its dynamic range."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

#Preview {
    PublishView(model: PublishViewModel()).environmentObject(PreferenceViewModel())
}

/// Owns a publisher only for the lifetime of the standalone lifecycle-test sheet.
struct StandalonePublishView: View {
    @StateObject private var model = PublishViewModel()
    var body: some View { PublishView(model: model) }
}
