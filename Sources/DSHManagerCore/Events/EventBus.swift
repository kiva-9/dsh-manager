import Foundation

public struct EventEnvelope<Event: Sendable>: Sendable, Identifiable {
    public let id: UInt64
    public let sequence: UInt64
    public let event: Event
    public let publishedAt: Date

    public init(id: UInt64, sequence: UInt64, event: Event, publishedAt: Date) {
        self.id = id
        self.sequence = sequence
        self.event = event
        self.publishedAt = publishedAt
    }

    public func gap(after lastConsumedSequence: UInt64?) -> EventSequenceGap? {
        guard let lastConsumedSequence, sequence > lastConsumedSequence + 1 else { return nil }
        return EventSequenceGap(expectedSequence: lastConsumedSequence + 1,
                                receivedSequence: sequence,
                                missingCount: sequence - lastConsumedSequence - 1)
    }
}

extension EventEnvelope: Codable where Event: Codable {}
extension EventEnvelope: Equatable where Event: Equatable {}
extension EventEnvelope: Hashable where Event: Hashable {}

public struct EventSequenceGap: Sendable, Codable, Hashable {
    public let expectedSequence: UInt64
    public let receivedSequence: UInt64
    public let missingCount: UInt64
}

public struct EventBusMetrics: Sendable, Codable, Hashable {
    public let nextSequence: UInt64
    public let subscriberCount: Int
    public let droppedEventCount: UInt64
}

public struct EventBusSubscriptionStats: Sendable, Codable, Hashable {
    public let lastSequence: UInt64
    public let droppedCount: UInt64
    public let bufferedCount: Int
    public let isActive: Bool
}

public struct EventSubscription<Event: Sendable>: AsyncSequence, Sendable {
    public typealias Element = EventEnvelope<Event>

    public let bus: EventBus<Event>
    public let id: UUID

    public struct AsyncIterator: AsyncIteratorProtocol, Sendable {
        let bus: EventBus<Event>
        let id: UUID

        public mutating func next() async -> EventEnvelope<Event>? {
            let bus = self.bus
            let id = self.id
            return await withTaskCancellationHandler {
                await bus.next(for: id)
            } onCancel: {
                Task { await bus.cancel(id) }
            }
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(bus: bus, id: id)
    }

    public func cancel() async {
        await bus.cancel(id)
    }
}

public actor EventBus<Event: Sendable> {
    private struct Subscriber {
        var buffer: [EventEnvelope<Event>] = []
        var continuation: CheckedContinuation<EventEnvelope<Event>?, Never>?
        var lastSequence: UInt64
        var droppedCount: UInt64 = 0
        var isActive = true

        init(lastSequence: UInt64) {
            self.lastSequence = lastSequence
        }
    }

    private let capacity: Int
    private var sequence: UInt64 = 0
    private var subscribers: [UUID: Subscriber] = [:]
    private var totalDroppedEventCount: UInt64 = 0

    public init(capacity: Int = 256) {
        precondition(capacity > 0, "EventBus capacity must be greater than zero")
        self.capacity = capacity
    }

    public func subscribe() -> EventSubscription<Event> {
        let id = UUID()
        subscribers[id] = Subscriber(lastSequence: sequence)
        return EventSubscription(bus: self, id: id)
    }

    @discardableResult
    public func publish(_ event: Event) -> UInt64 {
        sequence += 1
        let envelope = EventEnvelope(id: sequence, sequence: sequence, event: event, publishedAt: Date())
        for id in Array(subscribers.keys) {
            deliver(envelope, to: id)
        }
        return sequence
    }

    public func next(for id: UUID) async -> EventEnvelope<Event>? {
        guard var subscriber = subscribers[id], subscriber.isActive else { return nil }
        if !subscriber.buffer.isEmpty {
            let envelope = subscriber.buffer.removeFirst()
            subscriber.lastSequence = envelope.sequence
            subscribers[id] = subscriber
            return envelope
        }
        return await withCheckedContinuation { continuation in
            subscriber.continuation = continuation
            subscribers[id] = subscriber
        }
    }

    public func cancel(_ id: UUID) async {
        guard var subscriber = subscribers.removeValue(forKey: id) else { return }
        subscriber.isActive = false
        subscriber.buffer.removeAll()
        let continuation = subscriber.continuation
        subscriber.continuation = nil
        continuation?.resume(returning: nil)
    }

    public func finish() async {
        for id in Array(subscribers.keys) {
            await cancel(id)
        }
    }

    public func stats(for id: UUID) -> EventBusSubscriptionStats {
        guard let subscriber = subscribers[id] else {
            return EventBusSubscriptionStats(lastSequence: sequence, droppedCount: 0, bufferedCount: 0, isActive: false)
        }
        return EventBusSubscriptionStats(lastSequence: subscriber.lastSequence,
                                          droppedCount: subscriber.droppedCount,
                                          bufferedCount: subscriber.buffer.count,
                                          isActive: subscriber.isActive)
    }

    public var metrics: EventBusMetrics {
        EventBusMetrics(nextSequence: sequence,
                        subscriberCount: subscribers.values.filter(\.isActive).count,
                        droppedEventCount: totalDroppedEventCount)
    }

    private func deliver(_ envelope: EventEnvelope<Event>, to id: UUID) {
        guard var subscriber = subscribers[id], subscriber.isActive else { return }
        if let continuation = subscriber.continuation {
            subscriber.continuation = nil
            subscriber.lastSequence = envelope.sequence
            continuation.resume(returning: envelope)
        } else {
            if subscriber.buffer.count == capacity {
                subscriber.buffer.removeFirst()
                subscriber.droppedCount += 1
                totalDroppedEventCount += 1
            }
            subscriber.buffer.append(envelope)
            subscriber.lastSequence = envelope.sequence
        }
        subscribers[id] = subscriber
    }
}
