import SwiftUI

public struct ManagerRootView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        _model = Bindable(wrappedValue: model)
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: sidebarVisibility) {
            ManagerSidebar(model: model)
        } detail: {
            page
                .frame(minWidth: 980, minHeight: 640)
        }
        .preferredColorScheme(preferredColorScheme)
        .sheet(isPresented: $model.isNewInstanceSheetPresented) {
            NewInstanceSheet(app: model)
        }
        .sheet(item: $model.taskRiskRequest) { request in
            TaskRiskConfirmationSheet(app: model, request: request)
        }
        .sheet(item: $model.restoreBackup) { backup in
            RestoreConfirmationSheet(app: model, backup: backup)
        }
        .accessibilityLabel("DSH Manager 管理窗口")
    }

    @ViewBuilder
    private var page: some View {
        switch model.route {
        case .overview:
            OverviewView(model: model)
        case .instances:
            InstanceListView(app: model)
        case .versions:
            VersionLineageView(app: model)
        case .logs:
            LogsView(app: model)
        case .maintenance:
            MaintenanceView(app: model)
        case .settings:
            SettingsView(app: model)
        }
    }

    private var sidebarVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { model.sidebarVisible ? .all : .detailOnly },
                set: { model.sidebarVisible = $0 != .detailOnly })
    }

    private var preferredColorScheme: ColorScheme? {
        switch model.settings.settings.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
