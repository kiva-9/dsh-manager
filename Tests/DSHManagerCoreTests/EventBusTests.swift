import Foundation
import Testing
@testable import DSHManagerCore

@Suite("EventBus")
struct EventBusTests {
    @Test("T51 three subscribers independently receive every event")
    func threeIndependentSubscribers() async throws {
        let bus = EventBus<Int>(capacity: 8)
        let first = await bus.subscribe()
        let second = await bus.subscribe()
        let third = await bus.subscribe()
        var firstIterator = first.makeAsyncIterator()
        var secondIterator = second.makeAsyncIterator()
        var thirdIterator = third.makeAsyncIterator()

        for value in 1...3 { _ = await bus.publish(value) }

        for expected in 1...3 {
            let firstEvent = try #require(await firstIterator.next())
            let secondEvent = try #require(await secondIterator.next())
            let thirdEvent = try #require(await thirdIterator.next())
            #expect(firstEvent.event == expected)
            #expect(secondEvent.event == expected)
            #expect(thirdEvent.event == expected)
            #expect(firstEvent.sequence == UInt64(expected))
            #expect(secondEvent.sequence == UInt64(expected))
            #expect(thirdEvent.sequence == UInt64(expected))
        }
        let metrics = await bus.metrics
        #expect(metrics.subscriberCount == 3)
        #expect(metrics.droppedEventCount == 0)
    }

    @Test("T51 a slow bounded subscriber drops oldest events without blocking others")
    func slowSubscriberDropsOldest() async throws {
        let bus = EventBus<Int>(capacity: 2)
        let slow = await bus.subscribe()
        let fast = await bus.subscribe()
        var fastIterator = fast.makeAsyncIterator()

        _ = await bus.publish(1)
        let firstFast = try #require(await fastIterator.next())
        #expect(firstFast.event == 1)
        _ = await bus.publish(2)
        let secondFast = try #require(await fastIterator.next())
        #expect(secondFast.event == 2)
        _ = await bus.publish(3)
        _ = await bus.publish(4)
        let thirdFast = try #require(await fastIterator.next())
        let fourthFast = try #require(await fastIterator.next())
        #expect(thirdFast.event == 3)
        #expect(fourthFast.event == 4)

        let stats = await bus.stats(for: slow.id)
        #expect(stats.droppedCount == 2)
        #expect(stats.bufferedCount == 2)
        var slowIterator = slow.makeAsyncIterator()
        let firstReceived = try #require(await slowIterator.next())
        #expect(firstReceived.event == 3)
        let gap = firstReceived.gap(after: 0)
        #expect(gap?.expectedSequence == 1)
        #expect(gap?.receivedSequence == 3)
        #expect(gap?.missingCount == 2)
        let secondReceived = try #require(await slowIterator.next())
        #expect(secondReceived.event == 4)
    }

    @Test("T51 cancelling one subscription does not affect another")
    func cancellationIsIsolated() async throws {
        let bus = EventBus<Int>(capacity: 4)
        let cancelled = await bus.subscribe()
        let active = await bus.subscribe()
        await cancelled.cancel()
        _ = await bus.publish(9)

        var cancelledIterator = cancelled.makeAsyncIterator()
        var activeIterator = active.makeAsyncIterator()
        #expect(await cancelledIterator.next() == nil)
        let activeEvent = try #require(await activeIterator.next())
        #expect(activeEvent.event == 9)
        #expect(await bus.stats(for: cancelled.id).isActive == false)
        #expect(await bus.stats(for: active.id).isActive)
    }

    @Test("T51 cancelling a suspended reader resumes it with completion")
    func cancelsSuspendedReader() async {
        let bus = EventBus<Int>(capacity: 4)
        let subscription = await bus.subscribe()
        let pending = Task { await bus.next(for: subscription.id) }
        await Task.yield()
        await subscription.cancel()
        #expect(await pending.value == nil)
    }

    @Test("T51 sequence numbers are monotonic across subscribers")
    func sequencesAreMonotonic() async {
        let bus = EventBus<String>(capacity: 4)
        _ = await bus.subscribe()
        #expect(await bus.publish("a") == 1)
        #expect(await bus.publish("b") == 2)
        #expect(await bus.publish("c") == 3)
        await bus.finish()
        #expect(await bus.metrics.subscriberCount == 0)
    }
}
