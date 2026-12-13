import SwiftUI

struct SceneOpenRequest: Equatable {
    let id = UUID()
    let url: URL
}

struct ContentView: View {
    enum Tab: Hashable {
        case playback, publish, settings, debug, codecs, licenses

        static let settingsPages: [Self] = [.debug, .codecs, .licenses]

        var title: String {
            switch self {
            case .playback: return String(localized: "Playback")
            case .publish: return String(localized: "Publish")
            case .settings: return String(localized: "Settings")
            case .debug: return String(localized: "Debug")
            case .codecs: return String(localized: "Device codecs", table: "CodecSupport")
            case .licenses: return String(localized: "Licenses")
            }
        }

        var icon: String {
            switch self {
            case .playback: return "play.rectangle"
            case .publish: return "dot.radiowaves.left.and.right"
            case .settings: return "gearshape"
            case .debug: return "ladybug"
            case .codecs: return "cpu"
            case .licenses: return "doc.text"
            }
        }
    }

    @StateObject private var mcp = SampleMcpController()
    @EnvironmentObject private var preference: PreferenceViewModel
    @Binding var appearance: String

    @State private var selection: Tab = .playback
    @State private var sceneOpenRequest: SceneOpenRequest?

    private var showsSettingsPage: Bool {
        Tab.settingsPages.contains(selection)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                ForEach([Tab.publish, .playback, .settings], id: \.self) { tab in
                    let isSelected = selection == tab || (tab == .settings && showsSettingsPage)
                    Button {
                        selection = tab
                    } label: {
                        Label(tab.title, systemImage: tab.icon)
                            .labelStyle(.iconOnly)
                            .font(.title3.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                            .frame(width: 40, height: 40)
                            .background(isSelected ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(tab.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.regularMaterial)

            Divider()

            NavigationStack {
                detail
                    .toolbar {
                        if showsSettingsPage {
                            ToolbarItem(placement: .navigation) {
                                Button {
                                    selection = .settings
                                } label: {
                                    Label(Tab.settings.title, systemImage: "chevron.left")
                                        .labelStyle(.iconOnly)
                                }
                                .help(Tab.settings.title)
                            }
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 900, minHeight: 620)
        .tint(.accentColor)
        .task {
            let controller = mcp
            controller.navigate = { selection = $0; controller.selected = $0 }
            await controller.start(preference: preference)
        }
        .onChange(of: selection) { _, value in mcp.selected = value }
        .onDisappear { Task { await mcp.stop() } }
        .onOpenURL { url in
            guard url.isFileURL, ["scene", "json"].contains(url.pathExtension.lowercased()) else { return }
            sceneOpenRequest = SceneOpenRequest(url: url)
            selection = .publish
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .playback: PlaybackView(model: mcp.playback)
        case .publish: PublishView(sceneOpenRequest: $sceneOpenRequest, model: mcp.publish)
        case .settings: MacSettingsView { selection = $0 }
        case .debug: DebugView(mcp: mcp, appearance: $appearance)
        case .codecs:
            CodecSupportView(showsDismissButton: false)
                .navigationTitle(Tab.codecs.title)
        case .licenses: LicensesView()
        }
    }
}
