import DSHManagerCore
import DSHManagerUI
import Foundation

@MainActor
public final class AutomaticUpdateService {
    private let services: ManagerServices
    private let notifications: (any ManagerNotificationCenter)?
    private let interval: Duration

    public init(services: ManagerServices,
                notifications: (any ManagerNotificationCenter)?,
                interval: Duration = .seconds(6 * 60 * 60)) {
        self.services = services
        self.notifications = notifications
        self.interval = interval
    }

    public func start() async {
        await checkOnce()
        while !Task.isCancelled {
            do { try await Task.sleep(for: interval) }
            catch { return }
            await checkOnce()
        }
    }

    public func checkOnce() async {
        let settings = (try? await services.settingsStore?.load()) ?? ManagerSettings()
        guard settings.automaticUpdateChecks else { return }
        let instances: [Instance]
        do { instances = try await services.instances.snapshot() }
        catch { return }
        for instance in instances {
            do {
                let availability = try await services.updates.check(instanceID: instance.id,
                                                                     channel: instance.desiredChannel,
                                                                     forceRefresh: true)
                guard availability.updateAvailable else { continue }
                var ready = false
                if settings.backgroundInstallToReady,
                   let prepared = try? await services.updates.prepare(instanceID: instance.id, target: availability.candidate),
                   case .ready = prepared.phase { ready = true }
                let version = availability.candidate.version.description
                await notifications?.notify(ManagerNotification(
                    id: UUID().uuidString,
                    instanceID: instance.id,
                    kind: .updateAvailable,
                    title: ready ? "DSH 更新已准备" : "发现 DSH 更新",
                    body: ready ? "\(instance.displayName) 已准备好版本 \(version)，请在版本页确认激活。"
                                : "\(instance.displayName) 可更新到 \(version)，请在版本页查看并准备更新。"))
            } catch {
                continue
            }
        }
    }
}
