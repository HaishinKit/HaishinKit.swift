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

    @State private var switchingSource = false
    @State private var showingSettings = false

    private var locked: Bool { model.hasActiveDestinations || model.isChangingDynamicRange }

    var body: some View {
        HSplitView {
            PublishSceneSidebar(model: model.sceneEditor, live: model.hasActiveDestinations)
                .disabled(model.source == .testSignal || recording.isActive)
                .frame(minWidth: 200, idealWidth: 240, maxWidth: 300)
            VSplitView {
                VStack(alignment: .leading, spacing: 16) {
                    mixerHeader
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
                        Spacer()
                        Group {
                            if model.source == .testSignal { Text(verbatim: "1280 × 720 · 30 fps · SDR") }
                            else { SceneCanvasCaption(editor: model.sceneEditor, frameRate: model.mixerFPS.rawValue) }
                        }.monospacedDigit()
                    }.font(.callout).foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)
                .frame(minHeight: 230)

                GeometryReader { geometry in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if model.isRecordingSignal {
                                Button(String(localized: "Stop signal recording")) { Task { try? await model.recordSignal(start: false) } }
                            }
                            controlPanel
                        }
                        .frame(minHeight: max(0, geometry.size.height - 8), alignment: .top)
                        .padding(.top, 8)
                    }
                }
                .frame(minHeight: 280)
            }
            .padding(24)
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)

        }
        .navigationTitle(String(localized: "Publish") + " · " + SessionStatus(state: model.overallReadyState, publishing: true).title)
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                MacSettingsView(publisher: model, appliesMixerSettings: false)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingSettings = false } } }
            }.frame(minWidth: 760, minHeight: 620)
        }
        .onAppear { model.startRunning(preference) }
        .onDisappear { model.stopRunning() }
        .task(id: sceneOpenRequest?.id) {
            if let request = sceneOpenRequest {
                await model.openSceneFileWhenReady(request.url)
                if !Task.isCancelled, sceneOpenRequest?.id == request.id { sceneOpenRequest = nil }
            }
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
    private var mixerHeader: some View {
        HStack(spacing: 8) {
            Text("Mixer output").font(.headline)
            Spacer(minLength: 8)
            testModeToggle
            PreviewWindowButton(controller: model.preview)
            RecordingToolbarControl(model: model, recording: recording, devices: captureDevices)
            Button { showingSettings = true } label: {
                Label(String(localized: "Settings"), systemImage: "gearshape").labelStyle(.iconOnly).frame(minWidth: 32, minHeight: 32)
            }.buttonStyle(.borderless).help(String(localized: "Settings"))
        }
    }

    private var testModeToggle: some View {
        Toggle(isOn: Binding(get: { model.source == .testSignal }, set: { enabled in
            guard !switchingSource else { return }
            switchingSource = true
            Task { @MainActor in
                defer { switchingSource = false }
                try? await model.setSource(enabled ? .testSignal : .camera, preference: preference)
            }
        })) {
            Label("Test mode", systemImage: "testtube.2").labelStyle(.iconOnly).frame(minWidth: 32, minHeight: 32)
        }
        .toggleStyle(.button).buttonStyle(.borderless)
        .background(model.source == .testSignal ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .help(model.source == .testSignal ? String(localized: "Turn off test mode and return to capture inputs.") : String(localized: "Enable test video and stereo tones in mixer output."))
        .accessibilityLabel(String(localized: "Test mode"))
        .disabled(switchingSource || locked || recording.isActive || model.captureIsStarting || model.isRecordingSignal)
    }

    @ViewBuilder private var controlPanel: some View {
        if let destination = model.destinations.first {
            PublishDestinationCard(publisher: model, destination: destination, number: 1)
        }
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
