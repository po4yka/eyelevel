import Foundation
import Testing

struct DashboardTests {
    private func row(_ status: LibrarySession.Status, seconds: Double?, date: String = "2026-12-18T00:01:00+04:00")
        -> LibrarySession
    {
        LibrarySession(
            id: URL(fileURLWithPath: "/data/gaze/" + UUID().uuidString), started: date,
            split: "train", scenario: "grid", camera: "test", lighting: "day", status: status,
            frames: nil, missing: status == .partial ? 2 : nil, bytes: 0, problem: nil, duration: seconds)
    }

    @Test func emptyAndUnavailable() {
        let empty = DashboardData()
        #expect(empty.fraction == nil && empty.measured == 0 && empty.byDay.isEmpty)
        #expect(empty.hdBytes == 0 && empty.fullHDBytes == 0)
        let invalid = DashboardData(rows: [
            row(.invalid, seconds: 200, date: ""), row(.unknown, seconds: nil),
            row(.complete, seconds: .nan), row(.partial, seconds: -1),
        ])
        #expect(invalid.measured == 0 && invalid.byDay.count == 1)
        #expect(invalid.byDay[""] == nil)
    }

    @Test func useRecordedDayAndKnownDurations() {
        let rows = [
            row(.complete, seconds: 60.25), row(.partial, seconds: 4.25),
            row(.unknown, seconds: nil, date: "2026-12-17T23:59:59-08:00"),
        ]
        let value = DashboardData(rows: rows)
        #expect(value.measured == 2 && value.seconds == 64.5)
        #expect(value.byDay["2026-12-18"]?.map(\.id) == Array(rows.prefix(2)).map(\.id))
        #expect(value.byDay["2026-12-17"]?.count == 1)
        #expect(DashboardData.time(value.seconds) == "1 min 4 s")
        #expect(DashboardData.time(3660) == "1 h 1 min")
        #expect(DashboardData.time(4.5) == "4.5 s")
        #expect(DashboardData.time(0.5) == "<1 s")
    }

    @Test func calendarBoundaries() throws {
        let zone = try #require(TimeZone(secondsFromGMT: 14400))
        let date = try Date("2024-01-31T21:00:00Z", strategy: .iso8601)
        let month = ActivityMonth(date: date, zone: zone, firstWeekday: 2)
        #expect(month.padding == 3 && month.days.count == 29)
        #expect(month.days.first == "2024-02-01" && month.days.last == "2024-02-29")
        let january = ActivityMonth(date: date, zone: .gmt, firstWeekday: 1)
        #expect(january.padding == 1 && january.days.count == 31)
    }

    @Test func oneReserveForAllRemainingTasks() throws {
        let profile = CollectionProfile(camera: CameraModeKey.key("camera"), scenarios: [.head, .grid])
        let tasks = try CollectionProgram(profiles: [profile]).tasks([])
        let summary = DashboardData(tasks: tasks)
        #expect(summary.fraction == 0 && summary.remaining == 2)
        let seconds = tasks.reduce(0) { $0 + $1.recordingPlan.suggestedSeconds }
        #expect(summary.hdBytes == RecordingSpace.required(size: .hd, seconds: Double(seconds)))
        #expect(summary.fullHDBytes == RecordingSpace.required(size: .fullHD, seconds: Double(seconds)))
        #expect(summary.fullHDBytes > summary.hdBytes)
    }

    @Test func verificationStates() {
        var session = row(.partial, seconds: 10)
        session.paused = true
        #expect(session.dashboardStatus == "Saved checks passed · Paused · 2 to repeat")
        session.verified = true
        #expect(session.dashboardStatus.hasPrefix("Verified"))
        session.status = .invalid
        session.verificationFailure = "changed"
        #expect(session.dashboardStatus == "Verification failed")
        #expect(row(.unknown, seconds: nil).dashboardStatus == "No verification report")
    }
}
