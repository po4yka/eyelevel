import Foundation
import Synchronization
import Testing

struct FrameSchedulerTests {
    @Test("One active frame and one pending frame: a new frame replaces the pending frame")
    func activeAndPending() throws {
        let scheduler = FrameScheduler<String>()

        let first = try #require(scheduler.submit("a").start)
        let second = scheduler.submit("b")
        let third = scheduler.submit("c")
        #expect(second.start == nil && !second.replaced)
        #expect(third.start == nil && third.replaced)

        var published = false
        let completion = scheduler.complete(first.identity) { published = true }
        let next = try #require(completion.next)
        #expect(completion.current && published)
        #expect(next.payload == "c")
        #expect(first.identity.frameID == 0 && next.identity.frameID == 2)
        #expect(first.identity.sessionID == next.identity.sessionID)

        // The pending frame is now the active frame, and no frame is pending.
        #expect(scheduler.submit("d").start == nil)
        #expect(scheduler.complete(next.identity).next?.payload == "d")
    }

    @Test("A change of epoch drops the pending frame and the result of the active frame")
    func epochChange() throws {
        let scheduler = FrameScheduler<String>()
        let old = try #require(scheduler.submit("old").start)
        _ = scheduler.submit("old pending")

        #expect(scheduler.advanceEpoch())
        #expect(!scheduler.advanceEpoch())

        // Work of the old epoch is in flight, so a frame of the new epoch does not start.
        #expect(scheduler.submit("new").start == nil)

        var published = false
        let completion = scheduler.complete(old.identity) { published = true }
        let next = try #require(completion.next)
        #expect(!completion.current && !published)
        #expect(next.payload == "new")
        #expect(next.identity.epoch == old.identity.epoch + 2)
        #expect(scheduler.complete(next.identity).current)
    }

    @Test("After the active frame completes with no pending frame, the next frame starts at once")
    func idle() throws {
        let scheduler = FrameScheduler<String>()
        let first = try #require(scheduler.submit("a").start)
        #expect(scheduler.complete(first.identity).next == nil)
        #expect(scheduler.submit("b").start != nil)
    }

    @Test("A change of epoch waits for a publication that is in progress")
    func epochChangeWaitsForPublication() throws {
        let scheduler = FrameScheduler<String>()
        let frame = try #require(scheduler.submit("a").start)
        let advanced = Mutex(false)
        let done = DispatchSemaphore(value: 0)

        _ = scheduler.complete(frame.identity) {
            DispatchQueue.global().async {
                _ = scheduler.advanceEpoch()
                advanced.withLock { $0 = true }
                done.signal()
            }
            Thread.sleep(forTimeInterval: 0.1)
            #expect(!advanced.withLock { $0 })
        }
        done.wait()
        #expect(advanced.withLock { $0 })
    }
}
