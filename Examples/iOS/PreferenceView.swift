import HaishinKit
import SwiftUI

struct InfoRow: View {
    let title: String
    let info: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: "info.circle")
                .foregroundColor(.blue)
        }
        .contentShape(Rectangle())
    }
}

struct PreferenceView: View {
    @EnvironmentObject var model: PreferenceViewModel
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    #endif
    @State private var showingInfo = false
    @State private var showingCodecs = false

    var body: some View {
        Form {
            #if os(iOS)
            Section {
                Button {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                } label: {
                    Label("App language", systemImage: "globe")
                        .frame(minHeight: 44)
                }
            } footer: {
                Text("Choose Japanese or English in this app’s iPhone or iPad Settings.")
            }
            #endif
            Section { SampleLicenseButton() }
            Section {
                HStack {
                    Text("URL")
                        .frame(width: 80, alignment: .leading)
                        .foregroundColor(.secondary)
                    TextField(Preference.default.uri, text: $model.uri)
                }.padding(.vertical, 4)
                HStack {
                    Text("Name")
                        .frame(width: 80, alignment: .leading)
                        .foregroundColor(.secondary)
                    TextField(Preference.default.streamName, text: $model.streamName)
                }.padding(.vertical, 4)
            } header: {
                HStack {
                    Text("Stream")
                    Spacer()
                    Button(action: { showingInfo = true }) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 22))
                            .foregroundColor(.blue)
                    }
                }
            }
            Section {
                Picker("Format", selection: $model.audioFormat) {
                    ForEach(AudioCodecSettings.Format.allCases, id: \.self) { format in
                        Text(String(describing: format)).tag(format)
                    }
                }
            } header: {
                Text("Audio Codec Settings")
            } footer: {
                Text("AAC is widely supported. Opus offers better quality at low bitrates.")
            }
            Section {
                #if !os(tvOS)
                SampleSoftwareCodecPicker(selection: $model.softwareVideoCodec)
                #endif
                Toggle(isOn: $model.isHDREnabled) {
                    Text("HDR Video")
                }.disabled(model.softwareVideoCodec != .system)
                Toggle(isOn: $model.isLowLatencyRateControlEnabled) {
                    Text("Low Latency Mode")
                }.disabled(model.softwareVideoCodec != .system)
                Picker("BitRate Mode", selection: $model.bitRateMode) {
                    ForEach(model.bitRateModes.filter { model.softwareVideoCodec == .system || $0 == .average || $0 == .constant }, id: \.description) { index in
                        Text(LocalizedStringKey(index.description)).tag(index)
                    }
                }
            } header: {
                Text("Video Codec Settings")
            } footer: {
                Text("HDR captures wider color range. Low latency reduces delay but may affect quality. Average bitrate is recommended for most streams.")
            }
            Section {
                Picker("Preview Type", selection: $model.viewType) {
                    ForEach(ViewType.allCases, id: \.self) { type in
                        Text(LocalizedStringKey(type.displayName)).tag(type)
                    }
                }
                Picker("Audio Capture", selection: $model.audioCaptureMode) {
                    ForEach(AudioSourceServiceMode.allCases, id: \.self) { view in
                        Text(LocalizedStringKey(view.rawValue)).tag(view)
                    }
                }
            } header: {
                Text("Capture Settings")
            } footer: {
                Text("Metal preview is faster. AudioEngine mode is recommended for stability.")
            }
            Section {
                Button(String(localized: "Device codecs", table: "CodecSupport")) { showingCodecs = true }
            }
            Section {
                Button(action: {
                    model.showPublishSheet.toggle()
                }, label: {
                    Text("Memory release test for PublishView")
                }).sheet(isPresented: $model.showPublishSheet, content: {
                    #if os(macOS)
                    StandalonePublishView()
                    #else
                    PublishView()
                    #endif
                })
            } header: {
                Text("Debug")
            }
        }
        .sheet(isPresented: $showingCodecs) { CodecSupportView() }
        #if os(iOS)
        .sheet(isPresented: $showingInfo) {
            InfoGuideView(showingInfo: $showingInfo)
        }
        #endif
    }
}

#Preview {
    PreferenceView()
}
