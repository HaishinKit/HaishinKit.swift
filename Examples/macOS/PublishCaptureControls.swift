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
        model.source == .testSignal || (devices.audioAuthorized && devices.audioInputs.contains { input in
            input.deviceID != MacCaptureDevices.none && (input.deviceID.isEmpty || devices.audios.contains { $0.id == input.deviceID })
        })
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
