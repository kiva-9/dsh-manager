import DSHManagerCore
import Darwin
import Foundation

HelperMain.main()

enum HelperMain {
    static func main() {
        let holder = RuntimeHolder()
        let ready = DispatchSemaphore(value: 0)
        Task.detached {
            var stage = HelperStartupFailure.arguments
            do {
                let configuration = try BrokerCommandLine.parse(Array(CommandLine.arguments.dropFirst()))
                stage = .receipt
                let runtime = try await BrokerRuntime(configuration: configuration)
                holder.set(runtime)
                stage = .controlSocket
                try await runtime.start()
                ready.signal()
            } catch {
                switch error {
                case BrokerConfigurationError.bootstrapCredentialInvalid: stage = .bootstrap
                case BrokerConfigurationError.childIdentityUnavailable: stage = .identity
                case BrokerConfigurationError.bootIDUnavailable: stage = .bootID
                case BrokerConfigurationError.writerLeaseContended: stage = .writerLeaseContended
                case BrokerConfigurationError.writerLeaseUnavailable: stage = .writerLeaseUnavailable
                case is ChildLaunchError: stage = .child
                default: break
                }
                FileHandle.standardError.write(Data((stage.diagnosticCode + "\n").utf8))
                exit(stage.rawValue)
            }
        }
        ready.wait()
        RunLoop.main.run()
    }
}

final class RuntimeHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var runtime: BrokerRuntime?

    func set(_ runtime: BrokerRuntime) {
        lock.lock()
        self.runtime = runtime
        lock.unlock()
    }
}
