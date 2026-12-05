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
                    if let issue = model.encodingConfigurationIssue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Button {
                        if model.readyState == .open { model.stopPublishing() }
                        else { model.startPublishing(preference) }
                    } label: {
                        HStack {
                            if model.isBusy { ProgressView().controlSize(.small) }
                            Label(model.readyState == .open ? String(localized: "Stop publishing") : String(localized: "Go live"),
                                  systemImage: model.readyState == .open ? "stop.fill" : "dot.radiowaves.left.and.right")
                        }.frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(model.readyState == .open ? .red : .accentColor)
                    .disabled(model.captureIsStarting || model.inputsAreUpdating || model.isBusy || model.isChangingDynamicRange || model.readyState == .connecting || model.readyState == .closing || (model.readyState == .closed && model.encodingConfigurationIssue != nil))
                    Text(String(localized: "Go live sends the preview and the selected audio input."))
                        .font(.callout).foregroundStyle(.secondary)
                }.padding(20)
            }
            .frame(minWidth: 280, idealWidth: 310, maxWidth: 360)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .navigationTitle(String(localized: "Publish") + " · " + SessionStatus(state: model.readyState, busy: model.isBusy, publishing: true).title)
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
        destinationSection
        additionalDestinationSection
        encoderSection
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

    private var destinationSection: some View {
        StudioSection(title: String(localized: "Destination"), subtitle: String(localized: "Where your broadcast goes")) {
            Text(String(localized: "SRT uses AAC and supports H.264/HEVC. WHIP uses Opus and H.264; enter the complete URL. SRT listener and WHIP authentication are not supported by this sample."))
                .font(.caption).foregroundStyle(.secondary)
            ConnectionFields().disabled(model.isBusy || model.readyState != .closed || model.isChangingDynamicRange)
            SessionStatus(state: model.readyState, busy: model.isBusy, publishing: true)
        }
    }

    private var additionalDestinationSection: some View {
        StudioSection(title: String(localized: "Second destination"), subtitle: String(localized: "RTMP/RTMPS + key, SRT caller URL (AAC), or WHIP URL (Opus). WHIP authentication is not configured by this sample.")) {
            Group {
                Text(String(localized: "Server URL")).font(.callout.weight(.medium))
                TextField(String(localized: "Server URL"), text: $model.additionalServer, prompt: Text(verbatim: "rtmps://example.com/live"))
                    .textFieldStyle(.roundedBorder)
                if PublishViewModel.usesStreamKey(model.additionalServer) {
                    Text(String(localized: "Stream name / key")).font(.callout.weight(.medium))
                    SecureField(String(localized: "Stream name or key"), text: $model.additionalStreamKey)
                        .textFieldStyle(.roundedBorder)
                }
            }.disabled(model.additionalState != .closed)
            HStack {
                SessionStatus(state: model.additionalState, publishing: true)
                Spacer()
                Button {
                    if model.additionalState == .open { model.stopAdditionalPublishing() }
                    else { model.startAdditionalPublishing(preference) }
                } label: {
                    Text(model.additionalState == .open ? String(localized: "Stop second output") : String(localized: "Start second output"))
                }
                .disabled(model.additionalState == .connecting || model.additionalState == .closing ||
                          (model.additionalState == .closed && (model.captureIsStarting || model.inputsAreUpdating || model.isChangingDynamicRange ||
                          model.encodingConfigurationIssue != nil || PublishViewModel.additionalPublishingURL(server: model.additionalServer, key: model.additionalStreamKey) == nil)))
            }
            if let issue = model.additionalIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var encoderSection: some View {
        StudioSection(title: String(localized: "Encoder"), subtitle: String(localized: "Settings for the next broadcast")) {
            Picker(String(localized: "Resolution"), selection: $model.outputResolution) {
                ForEach(OutputResolution.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker(String(localized: "Video codec"), selection: $model.outputCodec) {
                ForEach(OutputVideoCodec.allCases) { Text($0.rawValue).tag($0) }
            }
            if model.outputCodec.softwareCodec != .system {
                Text(String(localized: "AOM/VPX publishing uses 8-bit SDR over Enhanced RTMP. SRT and WebRTC do not support these formats in this sample. Changes apply to the next connection.", table: "CodecSupport")).font(.caption).foregroundStyle(.secondary)
                Text(preference.bitRateMode == .constant
                    ? String(localized: "Software encoding uses constant bitrate. VideoToolbox low-latency rate control is off.", table: "CodecSupport")
                    : String(localized: "Software encoding uses average bitrate (Variable is treated as Average). VideoToolbox low-latency rate control is off.", table: "CodecSupport"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.outputCodec == .hevcMain10 {
                Text(String(localized: "10-bit HLG over Enhanced RTMP requires a compatible server and player."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Stepper(String(localized: "Video: \(model.videoBitRate / 1000) kbps"), value: $model.videoBitRate, in: 100_000...20_000_000, step: 100_000)
            Stepper(String(localized: "Audio: \(model.audioBitRate / 1000) kbps"), value: $model.audioBitRate, in: 32_000...320_000, step: 16_000)
            Toggle(String(localized: "Hardware encoding"), isOn: Binding(get: { model.outputCodec.softwareCodec == .system && model.useHardwareEncoder }, set: { model.useHardwareEncoder = $0 })).disabled(model.outputCodec.softwareCodec != .system)
        }.disabled(locked)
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

#Preview {
    PublishView(model: PublishViewModel()).environmentObject(PreferenceViewModel())
}

/// Owns a publisher only for the lifetime of the standalone lifecycle-test sheet.
struct StandalonePublishView: View {
    @StateObject private var model = PublishViewModel()
    var body: some View { PublishView(model: model) }
}
