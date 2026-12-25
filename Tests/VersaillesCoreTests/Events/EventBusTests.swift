import Foundation
import Testing
@testable import VersaillesCore

@Test func eventBusPublishesToEverySubscriber() async {
    let bus = EventBus(bufferSize: 4)
    let first = await bus.subscribe()
    let second = await bus.subscribe()
    let event = AgentEvent.stateChanged(.listening)

    await bus.publish(event)

    var firstIterator = first.makeAsyncIterator()
    var secondIterator = second.makeAsyncIterator()
    #expect(await firstIterator.next() == event)
    #expect(await secondIterator.next() == event)
}

@Test func eventBusSlowSubscriberDropsOldestWithoutBlockingFastSubscriber() async {
    let bus = EventBus(bufferSize: 2)
    let slowStream = await bus.subscribe()
    let fastStream = await bus.subscribe()
    var slowIterator = slowStream.makeAsyncIterator()
    var fastIterator = fastStream.makeAsyncIterator()
    let events = (0..<10).map { AgentEvent.assistantSpeech("evento \($0)") }

    for event in events {
        await bus.publish(event)
        #expect(await fastIterator.next() == event)
    }

    #expect(await slowIterator.next() == events[8])
    #expect(await slowIterator.next() == events[9])
}
