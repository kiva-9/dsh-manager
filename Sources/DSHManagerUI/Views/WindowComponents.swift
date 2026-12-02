import DSHManagerCore
import SwiftUI

public struct NoticeBanner: View {
    let text: String
    let dismiss: () -> Void

    public init(text: String, dismiss: @escaping () -> Void) {
        self.text = text
        self.dismiss = dismiss
    }

    public var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(DesignTokens.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .lineLimit(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("关闭提示")
        }
        .padding(9)
        .background(DesignTokens.inset, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct ActivityLine: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(text).font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }
}

struct ChannelPicker: View {
    let selection: String
    let channels: [ChannelDescriptor]
    let change: @MainActor (String) -> Void

    var body: some View {
        Picker("更新渠道", selection: Binding(get: { selection }, set: { change($0) })) {
            if !channels.contains(where: { $0.name == selection }) {
                Text(selection).tag(selection)
            }
            ForEach(channels) { channel in
                Text("\(channel.name) · \(channel.resolvedVersion.description)").tag(channel.name)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .disabled(channels.isEmpty)
    }
}

struct RoundedRows: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DesignTokens.inset, in: RoundedRectangle(cornerRadius: DesignTokens.insetRadius))
    }
}

extension View {
    func roundedRows() -> some View { modifier(RoundedRows()) }
}

struct EmptyWindowState: View {
    let title: String
    let detail: String
    let icon: String

    var body: some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(detail))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
