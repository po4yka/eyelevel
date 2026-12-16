import Foundation
import Testing

struct SinkLifecycleTests {
    @Test func delayedClientList() {
        var sink = SinkLifecycle()
        let first = UUID()
        let second = UUID()
        let authorized = sink.authorize(first)
        #expect(authorized)
        #expect(sink.reconcile(streaming: []) == nil)
        let competing = sink.authorize(second)
        #expect(!competing)
        #expect(sink.reconcile(streaming: [second]) == nil)
        #expect(sink.reconcile(streaming: [first]) == first)
        let generation = sink.generation
        #expect(sink.reconcile(streaming: [first]) == nil)
        sink.disconnect(second)
        #expect(sink.generation == generation)
        #expect(sink.reconcile(streaming: []) == nil)
        #expect(sink.generation != generation)
        let next = sink.authorize(second)
        #expect(next)
        #expect(sink.reconcile(streaming: [second]) == second)
    }

    @Test func stopAndDisconnect() {
        var sink = SinkLifecycle()
        let first = UUID()
        let second = UUID()
        let authorized = sink.authorize(first)
        #expect(authorized)
        #expect(sink.reconcile(streaming: [], stopped: true) == nil)
        let next = sink.authorize(second)
        #expect(next)
        #expect(sink.reconcile(streaming: [second]) == second)
        let generation = sink.generation
        #expect(sink.reconcile(streaming: [second], stopped: true) == nil)
        #expect(sink.generation == generation)
        sink.disconnect(second)
        #expect(sink.generation != generation)
        #expect(sink.reconcile(streaming: [second]) == nil)
        let restarted = sink.authorize(first)
        #expect(restarted)
        sink.disconnect(first)
        #expect(sink.reconcile(streaming: [first]) == nil)
    }
}
