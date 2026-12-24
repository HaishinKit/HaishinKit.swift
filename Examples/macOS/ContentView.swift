import SwiftUI

struct SceneOpenRequest: Equatable {
    let id = UUID()
    let url: URL
}

struct ContentView: View {
    enum Tab: Hashable {
        case playback, publish, settings, debug, codecs, licenses

        var title: String {
            switch self {
            case .playback: return String(localized: "Playback")
            case .publish: return String(localized: "Publish")
            case .settings: return String(localized: "App settings")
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

    var body: some View {
        HStack(spacing: 0) {
            SampleNavigationSidebar(selection: $selection)

            Divider()

            NavigationStack {
                detail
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
        case .settings: MacSettingsView(publisher: mcp.publish)
        case .debug: DebugView(mcp: mcp, appearance: $appearance)
        case .codecs:
            CodecSupportView(showsDismissButton: false)
                .navigationTitle(Tab.codecs.title)
        case .licenses: LicensesView()
        }
    }
}

/// A fixed-width rail: dividers and flexible content must not widen the app menu.
struct SampleNavigationSidebar: View {
    @Binding var selection: ContentView.Tab
    typealias Tab = ContentView.Tab

    var body: some View {
        VStack(spacing: 8) {
            ForEach([Tab.publish, .playback, .settings, .debug, .codecs, .licenses], id: \.self) { tab in
                navigationButton(tab)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .frame(width: 56)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
    }

    private func navigationButton(_ tab: Tab) -> some View {
        let isSelected = selection == tab
        return Button {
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
        .help(selection == .publish && tab != .publish ? tab.title + " · " + String(localized: "Leaving Publish stops all outputs and recording.") : tab.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

}
