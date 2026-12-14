import Testing

struct BypassSwitchTests {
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
