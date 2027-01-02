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

/// A confirmation applies only to the live attempt that the user saw.
@MainActor
struct PublishStopTarget {
    let destination: PublishDestination
    let generation: UUID

    init(_ destination: PublishDestination) {
        self.destination = destination
        generation = destination.telemetryGeneration
    }

    func stop(using publisher: PublishViewModel) {
        guard destination.state == .open, destination.telemetryGeneration == generation else { return }
        publisher.stopPublishing(destination)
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
    @State private var stopTargets: [PublishStopTarget] = []
    @State private var confirmingStop = false

    private var locked: Bool { model.hasActiveDestinations || model.isChangingDynamicRange }

    var body: some View {
        HSplitView {
            SceneOutlineView(model: model.sceneEditor, live: model.hasActiveDestinations, canEdit: { model.source != .testSignal && !recording.isActive })
                .disabled(model.source == .testSignal || recording.isActive)
                .frame(minWidth: SceneOutlineLayoutMetrics.minimumWidth, idealWidth: SceneOutlineLayoutMetrics.preferredWidth, maxWidth: SceneOutlineLayoutMetrics.maximumWidth)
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
        .confirmationDialog("Stop live outputs?", isPresented: $confirmingStop) {
            Button("Stop \(stopTargets.count) outputs", role: .destructive) { stopTargets.forEach { $0.stop(using: model) }; stopTargets = [] }
            Button("Keep streaming", role: .cancel) { stopTargets = [] }
        } message: { Text("Only the live outputs selected when this dialog opened will stop. Connecting outputs are not canceled.") }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                MacSettingsView(publisher: model, appliesMixerSettings: false, showsPublisherControls: true)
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
                Label(String(localized: "Input and mixer settings"), systemImage: model.captureIssue == nil ? "slider.horizontal.3" : "exclamationmark.triangle").labelStyle(.iconOnly).frame(minWidth: 32, minHeight: 32)
            }.buttonStyle(.borderless).help(model.captureIssue ?? String(localized: "Input and mixer settings"))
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
        HStack {
            Label("Streaming outputs", systemImage: "dot.radiowaves.left.and.right").font(.headline)
            Spacer()
            Text("\(model.destinations.count)").monospacedDigit().foregroundStyle(.secondary)
            Button("Stop live outputs…", role: .destructive) {
                stopTargets = model.destinations.filter { $0.state == .open }.map(PublishStopTarget.init)
                confirmingStop = true
            }.controlSize(.small).disabled(!model.destinations.contains { $0.state == .open })
        }
        Text("Start and stop each destination independently.").font(.caption).foregroundStyle(.secondary)
        VStack(spacing: 0) {
            ForEach(Array(model.destinations.enumerated()), id: \.element.id) { index, destination in
                PublishDestinationRow(publisher: model, destination: destination, number: index + 1)
                if index < model.destinations.count - 1 { Divider().padding(.leading, 56) }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.separator.opacity(0.5)))
        Button { model.addDestination() } label: { Label(String(localized: "Add output"), systemImage: "plus") }
            .fixedSize().frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct PublishDestinationRow: View {
    @ObservedObject var publisher: PublishViewModel
    @ObservedObject var destination: PublishDestination
    let number: Int
    @EnvironmentObject private var preference: PreferenceViewModel
    @State private var showsSettings = false
    @State private var confirmingStop = false
    @State private var stopTarget: PublishStopTarget?
    @State private var hasReviewedDestination = false

    private var serviceName: String {
        let name = destination.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "Custom URL") : name
    }
    private var protocolName: String {
        guard let scheme = destination.protocolScheme, ["rtmp", "rtmps", "srt", "http", "https"].contains(scheme) else { return String(localized: "Destination not configured") }
        return scheme.uppercased()
    }
    private var configurationIssue: String? { destination.issue ?? publisher.encodingConfigurationIssue(for: destination) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.12))
                    CustomURLMark().stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round)).padding(5)
                }.frame(width: 32, height: 32).foregroundStyle(Color.accentColor)
                    .help(serviceName).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(serviceName).font(.callout.weight(.semibold)).lineLimit(1)
                    Text("Output \(number) · \(protocolName)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if destination.state == .open {
                        PublishOutputSparkline(destination: destination).id(destination.telemetryGeneration)
                    } else {
                        Text("\(destination.encoding.resolution.rawValue) · \(destination.encoding.codec.rawValue)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text("\(destination.encoding.frameRate.rawValue) fps · \(destination.encoding.videoBitRate / 1000) kbps")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                ConnectionHistoryButton(model: destination.history)
                Button {
                    if destination.state == .open { stopTarget = PublishStopTarget(destination); confirmingStop = true }
                    else if hasReviewedDestination { publisher.startPublishing(destination) }
                    else { showsSettings = true }
                } label: {
                    Group {
                        if destination.state == .connecting || destination.state == .closing {
                            ProgressView().controlSize(.small).frame(width: 18, height: 18)
                        } else {
                            Image(systemName: destination.state == .open ? "stop.circle.fill" : (configurationIssue != nil ? "arrow.clockwise.circle" : "play.circle"))
                                .font(.system(size: 22))
                                .foregroundStyle(destination.state == .open ? Color.red : (configurationIssue != nil ? .orange : .accentColor))
                        }
                    }.frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
                }.buttonStyle(.borderless)
                    .help(stateTitle + " · " + actionTitle)
                    .accessibilityLabel(Text("\(actionTitle), output \(number)"))
                    .accessibilityValue(stateTitle)
                    .disabled(destination.state == .connecting || destination.state == .closing || (!destination.isActive && (!publisher.canStartPublishing || publisher.encodingConfigurationIssue(for: destination) != nil)))
                Button { showsSettings = true } label: {
                    Image(systemName: "gearshape").frame(minWidth: 32, minHeight: 32)
                }.buttonStyle(.borderless)
                    .help(String(localized: "Settings for output \(number)"))
                    .accessibilityLabel(Text("Settings for output \(number)"))
            }
            if let issue = configurationIssue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(12)
        .background(destination.state == .open ? Color.green.opacity(0.10) : Color.clear)
        .overlay(alignment: .leading) {
            if destination.state == .open {
                RoundedRectangle(cornerRadius: 2).fill(Color.green).frame(width: 3).padding(.vertical, 8)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: destination.server) { _, _ in hasReviewedDestination = false }
        .onChange(of: destination.streamKey) { _, _ in hasReviewedDestination = false }
        .sheet(isPresented: $showsSettings) { settings }
        .confirmationDialog("Stop output \(number)?", isPresented: $confirmingStop) {
            Button("Stop this output", role: .destructive) { stopTarget?.stop(using: publisher); stopTarget = nil }
            Button("Keep streaming", role: .cancel) { stopTarget = nil }
        } message: { Text("Other outputs will keep streaming.") }
    }

    private var settings: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Destination settings").font(.headline)
                    Text("Output \(number) · \(serviceName)").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { hasReviewedDestination = true; showsSettings = false }.keyboardShortcut(.defaultAction)
            }.padding(20)
            Divider()
            Form {
                Section {
                    TextField("Display name", text: $destination.displayName, prompt: Text("Custom URL"))
                } header: {
                    Text("Display")
                } footer: {
                    Text("Shown in the output list. This does not change the server URL.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Section { Text("Connection settings last until the app closes. Review the destination here, then close this sheet and start the output.").foregroundStyle(.secondary) }
                if destination.isActive {
                    Section {
                        Text("Stop this output before changing connection or encoder settings.")
                        Text("These are next-connection settings for this app session. Active encoder details are shown in statistics.")
                    }.foregroundStyle(.secondary)
                }
                Section {
                    TextField(String(localized: "Server URL"), text: $destination.server, prompt: Text(verbatim: "rtmp:// · srt:// · https://"))
                    if PublishViewModel.usesStreamKey(destination.server) {
                        SecureField(String(localized: "Stream name / key"), text: $destination.streamKey)
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    Text(String(localized: "SRT uses AAC and H.264/HEVC. WHIP uses Opus and H.264. Use complete SRT caller or WHIP URLs. SRT listener and WHIP authentication are not supported."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(destination.isActive)
                Section("Video") { videoEncoder }.disabled(destination.isActive)
                Section("Audio") { audioEncoder }.disabled(destination.isActive)
                if destination.state == .open {
                    Section("Connection statistics") {
                        if let encoding = destination.activeEncodingDescription { LabeledContent("Active encoder", value: encoding) }
                        LabeledContent("Measured TX", value: freshReport.map { "\($0.currentBytesOutPerSecond * 8 / 1000) kbps" } ?? "—")
                        LabeledContent("Output FPS", value: destination.measuredFPS.map(String.init) ?? "—")
                        LabeledContent("Send queue", value: freshReport.map { "\($0.currentQueueBytesOut / 1024) KB" } ?? "—")
                        LabeledContent("Total sent data", value: sentData)
                        Text("These are sender measurements, not viewer playback.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let issue = configurationIssue {
                    Section { Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
                }
                Section {
                    Button("Remove output", role: .destructive) {
                        showsSettings = false
                        publisher.removeDestination(destination)
                    }.disabled(destination.isActive || publisher.destinations.count == 1)
                }
            }.formStyle(.grouped)
        }.frame(minWidth: 520, idealWidth: 560, minHeight: 600, idealHeight: 660)
    }
    private var stateTitle: String {
        switch destination.state {
        case .open: String(localized: "Live")
        case .connecting: String(localized: "Connecting…")
        case .closing: String(localized: "Stopping…")
        case .closed: configurationIssue != nil ? String(localized: "Needs attention") : String(localized: "Not streaming")
        }
    }
    private var freshReport: NetworkMonitorReport? {
        guard let observedAt = destination.networkReportObservedAt, ProcessInfo.processInfo.systemUptime - observedAt <= 2.5 else { return nil }
        return destination.networkReport
    }
    private var sentData: String {
        guard let report = destination.networkReport, report.totalBytesOut >= 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(report.totalBytesOut), countStyle: .file)
    }
    private var actionTitle: String {
        switch destination.state {
        case .open: String(localized: "Stop output…")
        case .connecting: String(localized: "Connecting…")
        case .closing: String(localized: "Stopping…")
        case .closed: hasReviewedDestination ? String(localized: "Start output") : String(localized: "Review destination before starting")
        }
    }

    private var videoEncoder: some View {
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
            Stepper(String(localized: "Bitrate: \(destination.encoding.videoBitRate / 1000) kbps"), value: $destination.encoding.videoBitRate, in: 100_000...20_000_000, step: 100_000)
            if destination.encoding.codec.softwareCodec != .system {
                Text(destination.encoding.bitRateMode == .constant
                    ? String(localized: "Software encoding uses constant bitrate. VideoToolbox low-latency rate control is off.", table: "CodecSupport")
                    : String(localized: "Software encoding uses average bitrate (Variable is treated as Average). VideoToolbox low-latency rate control is off.", table: "CodecSupport"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(String(localized: "AOM/VPX publishing uses 8-bit SDR over Enhanced RTMP. SRT and WebRTC do not support these formats in this sample. Changes apply to the next connection.", table: "CodecSupport")).font(.caption).foregroundStyle(.secondary)
            }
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
    private var audioEncoder: some View {
        VStack(alignment: .leading, spacing: 12) {
            Stepper(String(localized: "Bitrate: \(destination.encoding.audioBitRate / 1000) kbps"), value: $destination.encoding.audioBitRate, in: 32_000...320_000, step: 16_000)
            if PublishViewModel.usesStreamKey(destination.server) {
                Picker(String(localized: "Audio format"), selection: $destination.encoding.rtmpAudioFormat) {
                    ForEach(PublishEncodingSettings.rtmpAudioFormats, id: \.self) { Text(String(describing: $0).uppercased()).tag($0) }
                }
            }
        }
    }

}

/// Original scalable URL-link mark, drawn with native paths rather than a stock service icon.
private struct CustomURLMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x / 24, y: rect.minY + rect.height * y / 24)
        }
        path.move(to: point(10, 7))
        path.addCurve(to: point(20, 4), control1: point(14, 1), control2: point(19, 1))
        path.addCurve(to: point(18, 14), control1: point(24, 8), control2: point(22, 10))
        path.move(to: point(14, 17))
        path.addCurve(to: point(4, 20), control1: point(10, 23), control2: point(5, 23))
        path.addCurve(to: point(6, 10), control1: point(0, 16), control2: point(2, 14))
        path.move(to: point(8, 16))
        path.addLine(to: point(16, 8))
        return path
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
