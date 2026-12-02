import SwiftUI

struct PageToolbar: View {
    @Bindable var model: AppViewModel
    var primaryTitle: String
    var primaryAction: () -> Void
    var primaryDisabledReason: String?
    var showsInspectorToggle = false
    var showsPrimaryAction = true
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var supportsSearch: Bool {
        switch model.route {
        case .overview, .instances, .versions, .logs, .settings: return true
        case .maintenance: return false
        }
    }

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.pageTitle)
                    .font(DesignTokens.Typography.pageTitle)
                    .foregroundStyle(DesignTokens.Text.primary)
                if let observedAt = model.globalObservedAt {
                    FreshnessLabel(observedAt: observedAt)
                }
            }

            Spacer(minLength: DesignTokens.Spacing.sm)

            if supportsSearch {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(DesignTokens.Text.tertiary)
                        .accessibilityHidden(true)
                    TextField("搜索\(model.pageTitle)", text: $model.pageSearchText)
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 180, idealWidth: 240, maxWidth: 320)
                        .focused($searchFocused)
                        .accessibilityLabel("搜索\(model.pageTitle)")
                    if !model.pageSearchText.isEmpty {
                        Button {
                            model.pageSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(DesignTokens.Text.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                    }
                }
                Button("聚焦搜索") { searchFocused = true }
                    .hidden()
                    .keyboardShortcut("f", modifiers: [.command])
            }

            if showsInspectorToggle {
                Toggle("Inspector", isOn: $model.inspectorVisible)
                    .toggleStyle(.button)
                    .help("显示或隐藏当前详情")
                    .accessibilityLabel("显示或隐藏 Inspector")
            }

            if showsPrimaryAction {
                VStack(alignment: .trailing, spacing: 2) {
                    Button(primaryTitle, action: primaryAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(primaryDisabledReason != nil)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityLabel(primaryDisabledReason.map { AccessibilityLabels.disabledAction(primaryTitle, reason: $0) } ?? primaryTitle)
                        .help(primaryDisabledReason ?? primaryTitle)
                    if let primaryDisabledReason {
                        Text(primaryDisabledReason)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(DesignTokens.Text.secondary)
                            .frame(maxWidth: 220, alignment: .trailing)
                    }
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.xl)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .background(DesignTokens.Surface.canvas)
        .animation(DesignTokens.Motion.animation(DesignTokens.Motion.selection, reduceMotion: reduceMotion), value: model.route)
        .accessibilityElement(children: .contain)
    }
}
