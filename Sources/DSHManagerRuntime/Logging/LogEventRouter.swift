import Foundation
import DSHManagerCore
import DSHManagerStorage

/// Routes a Core EventBus stream through the structured logging boundary and republishes
/// sanitized events on an independent bus for any number of UI subscribers.
public actor LogEventRouter<Input: Sendable> {
    private let input: EventBus<Input>
    private let extract: @Sendable (Input) -> LogEvent?
    private let output: EventBus<LogEvent>
    private let logger: StructuredLogger
    private var subscription: EventSubscription<Input>?
    private var routingTask: Task<Void, Never>?

    public init(input: EventBus<LogEvent>,
                logger: StructuredLogger,
                output: EventBus<LogEvent> = EventBus(capacity: 256)) where Input == LogEvent {
        self.extract = { $0 }
        self.input = input
        self.logger = logger
        self.output = output
    }

    public init(processEvents: EventBus<ProcessEvent>, logger: StructuredLogger,
                output: EventBus<LogEvent> = EventBus(capacity: 256)) where Input == ProcessEvent {
        self.input = processEvents
        self.logger = logger
        self.output = output
        self.extract = { event in
            guard case .log(let log) = event else { return nil }
            return log
        }
    }

    public func subscribe() async -> EventSubscription<LogEvent> {
        await output.subscribe()
    }

    public func start() async {
        guard routingTask == nil else { return }
        let subscription = await input.subscribe()
        self.subscription = subscription
        let logger = self.logger
        let output = self.output
        routingTask = Task {
            for await envelope in subscription {
                guard !Task.isCancelled else { break }
                guard let log = extract(envelope.event) else { continue }
                let event: LogEvent
                do {
                    event = try await logger.persist(log)
                } catch {
                    event = Self.withheldEvent(for: log)
                    _ = try? await logger.persist(event)
                }
                await output.publish(event)
            }
        }
    }

    public func stop() async {
        routingTask?.cancel()
        routingTask = nil
        await subscription?.cancel()
        subscription = nil
    }

    private nonisolated static func withheldEvent(for event: LogEvent) -> LogEvent {
        LogEvent(id: event.id,
                 timestamp: event.timestamp,
                 instanceID: event.instanceID,
                 generationID: event.generationID,
                 transactionID: event.transactionID,
                 source: .manager,
                 level: .error,
                 message: "Log event withheld because secret scanning failed.",
                 metadata: ["reason_code": "log.secret_detected"],
                 redactionVersion: SecretRedactor.currentVersion)
    }
}
