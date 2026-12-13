import AVFoundation
import HaishinKit
import SwiftUI

struct PublishCaptureControls: View {
    @ObservedObject var model: PublishViewModel
    @ObservedObject var devices: MacCaptureDevices
    @ObservedObject var recording: MacRecordingController
    @EnvironmentObject private var preference: PreferenceViewModel

    var body: some View {
        StudioSection(title: String(localized: "Capture devices"), subtitle: String(localized: "Choose video and audio separately")) {
            Picker(String(localized: "Camera / capture card"), selection: Binding(get: { devices.videoID }, set: { id in
                Task { await model.selectVideoInput(id, preference: preference) }
            })) {
                Text(String(localized: "No video input")).tag(MacCaptureDevices.none)
                Text(String(localized: "System default")).tag("")
                ForEach(devices.videos) { Text(verbatim: $0.name).tag($0.id) }
                if !devices.videoID.isEmpty && devices.videoID != MacCaptureDevices.none && !devices.videos.contains(where: { $0.id == devices.videoID }) {
                    Text(String(localized: "Selected input is disconnected")).tag(devices.videoID)
                }
            }.disabled(model.source != .camera || recording.isActive || model.captureIsStarting)
            additionalInputs(.video)
            Picker(String(localized: "Audio input"), selection: Binding(get: { devices.audioID }, set: { id in
                Task { await model.selectAudioInput(id, preference: preference) }
            })) {
                Text(String(localized: "No audio input")).tag(MacCaptureDevices.none)
                Text(String(localized: "System default")).tag("")
                ForEach(devices.audios) { Text(verbatim: $0.name).tag($0.id) }
                if !devices.audioID.isEmpty && devices.audioID != MacCaptureDevices.none && !devices.audios.contains(where: { $0.id == devices.audioID }) {
                    Text(String(localized: "Selected input is disconnected")).tag(devices.audioID)
                }
            }.disabled(model.source != .camera || recording.isActive || model.captureIsStarting)
            additionalInputs(.audio)
            Text(String(localized: "Video tracks are selected in each capture ScreenObject. Audio tracks are mixed together. Screen sharing uses separate video tracks."))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(String(localized: "Refresh inputs")) { devices.refresh(); model.updateCaptureInputs(preference) }
                    .disabled(model.captureIsStarting || model.source != .camera)
                if devices.audioID != MacCaptureDevices.none && !devices.audioAuthorized {
                    Button(String(localized: "Request microphone access")) {
                        Task { _ = await AVCaptureDevice.requestAccess(for: .audio); devices.refresh(); model.updateCaptureInputs(preference) }
                    }
                }
            }
            if model.inputsAreUpdating { ProgressView(String(localized: "Updating inputs…")).controlSize(.small) }
            Toggle(String(localized: "Monitor audio on this Mac"), isOn: $devices.monitorAudio)
                .disabled(model.captureIsStarting)
            Text(String(localized: "Select the capture card's audio input to hear HDMI sound. Monitoring uses the Mac's current output; use headphones when monitoring a microphone."))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func additionalInputs(_ type: AVMediaType) -> some View {
        let inputs = type == .video ? devices.additionalVideos : devices.additionalAudios
        let available = type == .video ? devices.videos : devices.audios
        ForEach(inputs) { input in
            HStack {
                Picker(String(localized: "Track \(Int(input.id))"), selection: Binding(get: { input.deviceID }, set: { id in
                    Task { await model.selectAdditionalInput(id, track: input.id, type: type, preference: preference) }
                })) {
                    Text(String(localized: "No input")).tag(MacCaptureDevices.none)
                    ForEach(available) { Text(verbatim: $0.name).tag($0.id) }
                    if input.deviceID != MacCaptureDevices.none && !available.contains(where: { $0.id == input.deviceID }) {
                        Text(String(localized: "Selected input is disconnected")).tag(input.deviceID)
                    }
                }
                Button {
                    Task { await model.selectAdditionalInput(nil, track: input.id, type: type, preference: preference) }
                } label: { Image(systemName: "minus.circle") }
                .accessibilityLabel(String(localized: "Remove input"))
            }
        }
        .disabled(model.source != .camera || recording.isActive || model.captureIsStarting)
        Button(type == .video ? String(localized: "Add video input") : String(localized: "Add audio input")) { devices.addInput(type, excluding: type == .video ? model.screenCapture.trackIDs : []) }
            .disabled(model.source != .camera || recording.isActive || model.captureIsStarting || inputs.count >= 254)
    }
}

struct PublishRecordingControls: View {
    @ObservedObject var model: PublishViewModel
    @ObservedObject var recording: MacRecordingController
    @ObservedObject var devices: MacCaptureDevices
    @Binding var includeAudio: Bool

    private var audioAvailable: Bool {
        model.canRecordAudio
    }

    var body: some View {
        StudioSection(title: String(localized: "Recording"), subtitle: String(localized: "Record the mixed preview with StreamRecorder")) {
            Toggle(String(localized: "Include audio"), isOn: Binding(get: { includeAudio && audioAvailable }, set: { includeAudio = $0 })).disabled(recording.isActive || !audioAvailable)
            if !audioAvailable { Text(String(localized: "No audio input is enabled. The recording will contain video only.")).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button {
                    Task {
                        if recording.isActive { await recording.finish() }
                        else { await model.startPreviewRecording(includeAudio: includeAudio && audioAvailable) }
                    }
                } label: {
                    if recording.isTransitioning { ProgressView().controlSize(.small) }
                    Label(recording.isActive ? String(localized: "Stop recording") : String(localized: "Record preview"), systemImage: recording.isActive ? "stop.circle.fill" : "record.circle")
                }.disabled(recording.isTransitioning || (!recording.isActive && !model.canRecordPreview))
                if let start = recording.startedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Int(max(0, context.date.timeIntervalSince(start)))
                        Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit().foregroundStyle(.red)
                    }
                }
            }
            if let file = recording.latestFile {
                Text(String(localized: "Recording ready")).font(.callout.weight(.medium))
                Text(verbatim: file.lastPathComponent).font(.caption).lineLimit(2).textSelection(.enabled)
                Button(String(localized: "Save recording as…")) { Task { await recording.saveCopy() } }.disabled(recording.isSaving)
            }
            Button(String(localized: "Open recordings folder")) { recording.openFolder() }
            Text(String(localized: "MP4 · H.264 / AAC · SDR. Recording is independent of publishing. Files are retained in the app's recordings folder; save a copy to export."))
                .font(.caption).foregroundStyle(.secondary)
            if let issue = recording.issue { Label(issue, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.red).textSelection(.enabled) }
        }
    }
}

struct RecordingToolbarControl: View {
    @ObservedObject var model: PublishViewModel
    @ObservedObject var recording: MacRecordingController
    @ObservedObject var devices: MacCaptureDevices
    @State private var includesAudio = true
    @State private var showsDetails = false

    var body: some View {
        Group {
            if recording.state == .recording, let start = recording.startedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    control(elapsed: elapsedTime(from: start, to: context.date))
                }
            } else {
                control(elapsed: nil)
            }
        }
        .popover(isPresented: $showsDetails, arrowEdge: .top) {
            PublishRecordingControls(model: model, recording: recording, devices: devices, includeAudio: $includesAudio)
                .frame(width: 320).padding(16)
        }
        .onChange(of: recording.state) { old, state in
            if state == .starting { showsDetails = false }
            // Don't activate a background app when recording finishes.
            if state == .idle, old != .idle, NSApp.isActive { showsDetails = true }
        }
    }

    private func control(elapsed: String?) -> some View {
        Button {
            if recording.state == .recording { Task { await recording.finish() } }
            else { showsDetails.toggle() }
        } label: {
            HStack(spacing: 6) {
                if recording.isTransitioning {
                    ProgressView().controlSize(.small).frame(width: 18, height: 18)
                } else {
                    Image(systemName: recording.state == .recording ? "record.circle.fill" : (recording.issue != nil ? "exclamationmark.circle" : (recording.latestFile != nil ? "folder" : "record.circle")))
                        .foregroundStyle(recording.state == .recording ? Color.red : Color.primary)
                        .accessibilityHidden(true)
                }
                if let elapsed { Text(verbatim: elapsed).monospacedDigit() }
            }.frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(recording.isTransitioning)
        .help(recording.state == .recording ? String(localized: "Stop recording") : String(localized: "Recording controls and saved files"))
        .accessibilityLabel(recording.state == .recording ? String(localized: "Stop recording") : String(localized: "Recording controls and saved files"))
    }

    private func elapsedTime(from start: Date, to now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(start)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

struct PublishInputSettings: View {
    @ObservedObject var model: PublishViewModel
    @ObservedObject var devices: MacCaptureDevices
    @ObservedObject var recording: MacRecordingController
    @EnvironmentObject private var preference: PreferenceViewModel
    @State private var advanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PublishCaptureControls(model: model, devices: devices, recording: recording)
            ScreenSourceControls(source: model.screenCapture) { track in model.sceneEditor.addLayer(.input, inputTrack: track) }
                .disabled(model.captureIsStarting || model.source == .testSignal || recording.isActive)
            if AVCaptureDevice.authorizationStatus(for: .video) != .authorized {
                Button(String(localized: "Request camera access")) { model.requestCameraAccess(preference) }
                    .disabled(model.captureIsStarting || model.hasActiveDestinations || recording.isActive)
            }
            Picker(String(localized: "Frame rate"), selection: $model.currentFPS) {
                ForEach(FPS.allCases) { Text("\($0.rawValue) fps").tag($0) }
            }.pickerStyle(.segmented).disabled(recording.isActive || model.source == .testSignal)
            Picker(String(localized: "Effect"), selection: $model.visualEffectItem) {
                ForEach(VideoEffectItem.allCases) { effect in Text(effect == .none ? String(localized: "Original") : String(localized: "Monochrome")).tag(effect) }
            }.disabled(model.source == .testSignal)
            if let issue = model.captureIssue { Text(issue).foregroundStyle(.secondary) }
            DisclosureGroup(String(localized: "Advanced validation"), isExpanded: $advanced) { VQMetrixPanel(publisher: model) }
        }
    }
}
