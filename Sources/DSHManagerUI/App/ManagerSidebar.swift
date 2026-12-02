import DSHManagerCore
import SwiftUI

struct ManagerSidebar: View {
    @Bindable var model: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding(
                get: { model.route },
                set: { route in
                    guard let route else { return }
                    Task { await model.select(route) }
                }
            )) {
                Section {
                    ForEach(ManagerRoute.allCases) { route in
                        Label {
                            Text(route.title)
                                .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                        } icon: {
                            Image(systemName: route.symbol)
                                .foregroundStyle(DesignTokens.Accent.primary)
                        }
                        .listRowSeparator(.hidden)
                        .tag(route)
                        .accessibilityLabel("\(route.title)页面")
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                    }
                } header: {
                    Text("Manager")
                        .foregroundStyle(DesignTokens.Text.tertiary)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .frame(minWidth: 200, idealWidth: 224, maxWidth: 256)

            Divider()

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: model.globalStatusLabel == "所有实例均已就绪" ? "checkmark.circle.fill" : "internaldrive")
                        .foregroundStyle(model.globalStatusLabel == "所有实例均已就绪" ? DesignTokens.Status.ready : DesignTokens.Status.info)
                        .accessibilityHidden(true)
                    Text(model.globalStatusLabel)
                        .font(DesignTokens.Typography.secondary.weight(.medium))
                        .lineLimit(2)
                }
                if let observedAt = model.globalObservedAt {
                    FreshnessLabel(observedAt: observedAt)
                }
                if let transaction = model.maintenance.activeTransactions.first {
                    Label(transaction.phase.displayLabel, systemImage: "arrow.triangle.2.circlepath")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Status.working)
                        .lineLimit(2)
                }
                HStack {
                    Button("关于") {
                        model.route = .settings
                        Task { await model.select(.settings) }
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                    Text("DSH Manager")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Text.tertiary)
                }
            }
            .padding(DesignTokens.Spacing.sm)
            .background(DesignTokens.Surface.sidebar)
        }
        .background(DesignTokens.Surface.sidebar)
        .animation(DesignTokens.Motion.animation(DesignTokens.Motion.selection, reduceMotion: reduceMotion), value: model.route)
        .accessibilityLabel("Manager 主导航")
    }
}
