import SwiftUI

/// Presentation-only components used by Studio and the HaishinKit macOS sample.
/// Keep this file identical in both apps; each caller supplies its model and actions.
enum SceneOutlineLayoutMetrics {
    static let minimumWidth: CGFloat = 240
    static let preferredWidth: CGFloat = 280
    static let maximumWidth: CGFloat = 320
    static let panelInset: CGFloat = 12
}

struct SceneOutlinePanel<Actions: View, Content: View>: View {
    private let actions: Actions
    private let content: Content
    init(@ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.actions = actions()
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Label("Scenes and sources", systemImage: "sidebar.left").font(.headline)
                Spacer(minLength: 0)
                actions
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) { content }.padding(2)
            }
        }
        .padding(SceneOutlineLayoutMetrics.panelInset)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct SceneOutlineSourceRow<Content: View, Actions: View>: View {
    private let selected: Bool
    private let content: Content
    private let actions: Actions
    init(selected: Bool, @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.selected = selected
        self.content = content()
        self.actions = actions()
    }
    var body: some View {
        HStack(spacing: 8) {
            content.layoutPriority(1)
            actions.fixedSize()
        }
        .font(.callout).frame(minHeight: 32)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}

/// Explorer-like disclosure: only the leading chevron expands the tree.
struct SceneExplorerStyle: DisclosureGroupStyle {
    let isCurrent: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                        configuration.isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold)).frame(width: 24, height: 32)
                }
                .buttonStyle(.borderless)
                .help(configuration.isExpanded ? String(localized: "Collapse scene sources") : String(localized: "Expand scene sources"))
                .accessibilityLabel(configuration.isExpanded ? String(localized: "Collapse scene sources") : String(localized: "Expand scene sources"))
                .accessibilityValue(configuration.isExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
                configuration.label
            }
            .padding(.horizontal, 4)
            .background(isCurrent ? Color.accentColor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 4))
            if configuration.isExpanded {
                configuration.content.padding(.leading, 24).padding(.bottom, 4)
            }
        }
    }
}
