import DSHManagerCore
import SwiftUI

struct RuntimeLineageView: View {
    let nodes: [LineageNode]
    let selection: RuntimeGenerationID?
    let onSelect: (RuntimeGenerationID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 0) {
                ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                    HStack(alignment: .top, spacing: 0) {
                        nodeView(node)
                        if index < nodes.count - 1 {
                            Rectangle()
                                .fill(node.role == .current ? DesignTokens.Accent.primary : DesignTokens.Border.strong)
                                .frame(width: 28, height: 2)
                                .padding(.top, 18)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            .padding(.vertical, DesignTokens.Spacing.sm)
        }
        .animation(DesignTokens.Motion.animation(DesignTokens.Motion.lineage, reduceMotion: reduceMotion), value: nodes.map(\.id))
        .accessibilityLabel("Runtime lineage，按激活时间排列，共 \(nodes.count) 个世代")
    }

    private func nodeView(_ node: LineageNode) -> some View {
        Button {
            onSelect(node.id)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                marker(node)
                    .frame(width: 36, height: 36)
                Text(node.exactVersion ?? "元数据缺失")
                    .font(DesignTokens.Typography.technical)
                    .lineLimit(1)
                    .frame(maxWidth: 150, alignment: .leading)
                    .truncationMode(.middle)
                Text(node.role.label)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(color(for: node))
                Text(node.activatedAt.map(AccessibilityFormats.date) ?? "尚未激活")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.tertiary)
                    .frame(maxWidth: 150, alignment: .leading)
                if let nodeVersion = node.nodeVersion {
                    Text("Node \(nodeVersion)")
                        .font(DesignTokens.Typography.metadata)
                        .foregroundStyle(DesignTokens.Text.secondary)
                }
                Label("\(node.backups.count) 个备份", systemImage: "shield")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(DesignTokens.Text.secondary)
            }
            .padding(DesignTokens.Spacing.xs)
            .frame(width: 166, alignment: .topLeading)
            .background(selection == node.id ? DesignTokens.Surface.selected : Color.clear,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.panel))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.panel)
                    .strokeBorder(selection == node.id ? DesignTokens.Accent.primary : DesignTokens.Border.hairline,
                                  lineWidth: selection == node.id ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(node.accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("选择此世代以查看来源、完整性与允许动作")
    }

    private func marker(_ node: LineageNode) -> some View {
        ZStack {
            if node.exactVersion == nil {
                Circle()
                    .stroke(DesignTokens.Text.tertiary,
                            style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            } else if node.role == .current {
                Circle().fill(DesignTokens.Accent.primary)
            } else {
                Circle()
                    .strokeBorder(node.role == .failed ? DesignTokens.Status.failed : DesignTokens.Border.strong,
                                  lineWidth: node.role == .failed ? 3 : 1.5)
            }
            Image(systemName: node.role == .failed ? "xmark" : (node.role == .current ? "checkmark" : "circle.fill"))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(node.role == .current ? DesignTokens.Accent.onPrimary : color(for: node))
                .accessibilityHidden(true)
        }
    }

    private func color(for node: LineageNode) -> Color {
        if node.exactVersion == nil { return DesignTokens.Text.tertiary }
        switch node.role {
        case .current: return DesignTokens.Accent.primary
        case .failed: return DesignTokens.Status.failed
        case .rollbackCandidate: return DesignTokens.Status.working
        case .previous, .historical, .staged: return DesignTokens.Text.secondary
        }
    }
}
