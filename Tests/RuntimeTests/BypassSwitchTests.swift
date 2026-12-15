import Foundation
import Testing

struct BypassSwitchTests {
    @Test func atomicPublication() {
        let bypass = BypassSwitch()
        let started = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        bypass.withCause { cause in
            #expect(cause == nil)
            DispatchQueue.global().async {
                started.signal()
                bypass.set(.user, true)
                done.signal()
            }
            #expect(started.wait(timeout: .now() + 2) == .success)
            #expect(done.wait(timeout: .now() + 0.05) == .timedOut)
        }
        #expect(done.wait(timeout: .now() + 2) == .success)
        #expect(bypass.cause == .user)
    }

    @Test("Center Stage is the cause while it is active, and its end keeps the bypass of the user")
    func causes() {
        let bypass = BypassSwitch()
        #expect(bypass.cause == nil)
        bypass.set(.user, true)
        #expect(bypass.cause == .user)
        bypass.set(.centerStage, true)
        #expect(bypass.cause == .centerStage)
        // The end of Center Stage does not end the bypass of the user.
        bypass.set(.centerStage, false)
        #expect(bypass.cause == .user)
        // A second end changes nothing.
        bypass.set(.user, false)
        bypass.set(.user, false)
        #expect(bypass.cause == nil)
    }
}
