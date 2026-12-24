import HaishinKit
import SwiftUI

@available(iOS 27.0, *)
struct ScreenCaptureView: View {
    @EnvironmentObject private var preference: PreferenceViewModel
    #if canImport(ScreenCaptureKit) && !targetEnvironment(simulator)
    @StateObject private var model = ScreenCaptureViewModel()

    #endif

    var body: some View {
        #if !canImport(ScreenCaptureKit) || targetEnvironment(simulator)
        NavigationStack {
            Form {
                Label(String(localized: "Screen capture requires Xcode 27 and a supported iOS 27 device.", table: "ScreenCapture"), systemImage: "info.circle")
            }
            .navigationTitle(String(localized: "Screen sharing", table: "ScreenCapture"))
        }
        #else
        NavigationStack {
            Form {
                Section {
                    Text(String(localized: "Share your display or this app, then start publishing using your saved connection settings.", table: "ScreenCapture"))
                    if !model.isSharing {
                        Button {
                            model.chooseContent(inApp: false, preference: preference)
                        } label: {
                            Label(String(localized: "Share display…", table: "ScreenCapture"), systemImage: "rectangle.on.rectangle")
                                .frame(minHeight: 44)
                        }
                        Button {
                            model.chooseContent(inApp: true, preference: preference)
                        } label: {
                            Label(String(localized: "Share this app…", table: "ScreenCapture"), systemImage: "app")
                                .frame(minHeight: 44)
                        }
                    } else {
                        Label(String(localized: "Sharing selected content", table: "ScreenCapture"), systemImage: "record.circle")
                        LabeledContent(String(localized: "Microphone", table: "ScreenCapture"), value: model.microphoneEnabled
                            ? String(localized: "On", table: "ScreenCapture") : String(localized: "Off", table: "ScreenCapture"))
                    }
                } header: { Text(String(localized: "Capture", table: "ScreenCapture")) }
                footer: { Text(String(localized: "App audio is included when available. Choose microphone access in the system picker. Watch the stream on the receiving device. SRT uses caller mode in this example.", table: "ScreenCapture")) }
                .disabled(model.isBusy || model.isPicking || !model.isAvailable)

                if model.isSharing {
                    Section {
                        switch model.readyState {
                        case .closed:
                            Button(String(localized: "Start publishing", table: "ScreenCapture")) { model.startPublishing() }
                                .frame(minHeight: 44)
                        case .open:
                            Label(String(localized: "Publishing", table: "ScreenCapture"), systemImage: "dot.radiowaves.left.and.right")
                            Button(String(localized: "Stop publishing", table: "ScreenCapture")) { model.stopPublishing() }
                                .frame(minHeight: 44)
                        case .connecting:
                            ProgressView(String(localized: "Connecting…", table: "ScreenCapture"))
                        case .closing:
                            ProgressView(String(localized: "Disconnecting…", table: "ScreenCapture"))
                        }
                    } header: { Text(String(localized: "Broadcast", table: "ScreenCapture")) }
                    .disabled(model.isBusy)
                }
                if model.isSharing || model.isBusy || model.isPicking {
                    Section {
                        if model.isBusy { ProgressView(String(localized: "Updating capture…", table: "ScreenCapture")) }
                        Button(String(localized: "Stop sharing and publishing", table: "ScreenCapture"), role: .destructive) {
                            model.stopSharing()
                        }
                        .frame(minHeight: 44)
                        .disabled(model.isBusy && !model.isSharing)
                    }
                }
                if !model.isAvailable {
                    Section {
                        Label(String(localized: "Screen capture requires Xcode 27 and a supported iOS 27 device.", table: "ScreenCapture"), systemImage: "info.circle")
                    }
                }
                if let error = model.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    } header: { Text(String(localized: "Error", table: "ScreenCapture")) }
                }
            }
            .navigationTitle(String(localized: "Screen sharing", table: "ScreenCapture"))
        }
        .onDisappear { model.stopSharing() }
        #endif
    }
}
