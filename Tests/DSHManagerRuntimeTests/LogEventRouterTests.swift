import Foundation
import XCTest
import DSHManagerCore
@testable import DSHManagerRuntime

final class LogEventRouterTests: XCTestCase {
    func testRouterMulticastsSanitizedEventsWithoutStealingInput() async throws {
        let input = EventBus<LogEvent>()
        let output = EventBus<LogEvent>()
        let store = RecordingLogStore()
        let logger = StructuredLogger(store: store)
        let secret = "router-canary-1234567890"
        await logger.registerSecret(secret)
        let router = LogEventRouter(input: input, logger: logger, output: output)
        let firstUI = await router.subscribe()
        let secondUI = await router.subscribe()
        let independentInput = await input.subscribe()
        await router.start()

        let original = loggingEvent(message: "token=\(secret)", metadata: ["pid": "9"])
        _ = await input.publish(original)

        var inputIterator = independentInput.makeAsyncIterator()
        let independentEnvelope = await inputIterator.next()
        XCTAssertEqual(independentEnvelope?.event.id, original.id)
        XCTAssertTrue(independentEnvelope?.event.message.contains(secret) == true)

        let firstReceived = expectation(description: "first UI subscriber")
        let secondReceived = expectation(description: "second UI subscriber")
        Task {
            var iterator = firstUI.makeAsyncIterator()
            if let envelope = await iterator.next() {
                XCTAssertEqual(envelope.event.id, original.id)
                XCTAssertFalse(envelope.event.message.contains(secret))
                XCTAssertEqual(envelope.event.metadata["pid"], "9")
            } else {
                XCTFail("First UI subscriber did not receive an event")
            }
            firstReceived.fulfill()
        }
        Task {
            var iterator = secondUI.makeAsyncIterator()
            if let envelope = await iterator.next() {
                XCTAssertEqual(envelope.event.id, original.id)
                XCTAssertFalse(envelope.event.message.contains(secret))
            } else {
                XCTFail("Second UI subscriber did not receive an event")
            }
            secondReceived.fulfill()
        }
        await fulfillment(of: [firstReceived, secondReceived], timeout: 2)

        let stored = await store.events
        XCTAssertEqual(stored.count, 1)
        XCTAssertFalse(stored[0].message.contains(secret))
        await router.stop()
    }
}
