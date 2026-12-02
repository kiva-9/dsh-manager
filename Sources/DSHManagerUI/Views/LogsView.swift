import DSHManagerCore
import SwiftUI

public struct LogsView: View {
    let events: [LogEvent]
    let perform: @MainActor (ManagerAction) -> Void

    public init(events: [LogEvent], perform: @escaping @MainActor (ManagerAction) -> Void) {
        self.events = events
        self.perform = perform
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近日志").font(.headline)
                Spacer()
                Button("导出诊断…") { perform(.exportDiagnostics) }
            }
            if events.isEmpty {
                EmptyWindowState(title: "暂无日志", detail: "DSH 启动后，运行信息会显示在这里。", icon: "text.alignleft")
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(events) { event in
                                logRow(event)
                            }
                        }
                        .padding(.vertical, 5)
                    }
                    .roundedRows()
                    .onAppear {
                        if let id = events.last?.id { scroll.scrollTo(id, anchor: .bottom) }
                    }
                    .onChange(of: events.last?.id) { _, id in
                        if let id { scroll.scrollTo(id, anchor: .bottom) }
                    }
                }
            }
        }
        .padding(DesignTokens.edge)
    }

    private func logRow(_ event: LogEvent) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(event.timestamp.formatted(date: .omitted, time: .standard))
                .foregroundStyle(.secondary)
                .frame(width: 85, alignment: .leading)
            Text(level(event.level))
                .foregroundStyle(tint(event.level))
                .frame(width: 32, alignment: .leading)
            Text(event.message)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(.caption, design: .monospaced))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func level(_ level: LogLevel) -> String {
        switch level {
        case .debug: "调试"
        case .info, .notice: "信息"
        case .warning: "警告"
        case .error, .critical: "错误"
        }
    }

    private func tint(_ level: LogLevel) -> Color {
        switch level {
        case .warning, .error, .critical: DesignTokens.warning
        default: .secondary
        }
    }
}
