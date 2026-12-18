import Foundation
import SwiftUI
import Testing

struct AccuracyTests {
    private let json = """
        {
        "instrument":true, "fit":{"day":"2026-09-01","session":"fit"},
        "display_pixels":[2000,1000],"geometry_mm":[500,250,600,0,0,64],
        "pooled":TOTAL,
        "sessions":[{"session":"held","day":"2026-09-02","scenario":"grid",
        "overall":TOTAL,"poses":{"level":TOTAL},
        "targets":[{"target":[0.25,0.75],"eligible_frames":2,
        "right":GOOD,"left":GOOD,"binocular":PAIR},
        {"target":[0.75,0.25],"eligible_frames":1,
        "right":MISS,"left":MISS,"binocular":MISS}],
        "fixations":[
        {"index":0,"pose":"level","target":[0.25,0.75],"binocular":PAIR},
        {"index":1,"pose":"level","target":[0.75,0.25],"binocular":MISS}]}]}
        """
    private var report: String {
        json.replacing("TOTAL", with: #"{"eligible_frames":3,"right":GOOD,"left":GOOD,"binocular":PAIR}"#)
            .replacing(
                "GOOD",
                with:
                    #"{"frames":2,"bias_px":[100,-100],"jitter_px":{"fixations":1,"horizontal":{"median":0,"p95":1},"vertical":null},"diagnostic":{"horizontal":"within half budget"},"screen_px":{"median":150,"p95":160}}"#
            )
            .replacing(
                "PAIR",
                with:
                    #"{"frames":2,"screen_px":{"median":150,"p95":165},"direction_deg":{"median":1,"p95":3},"horizontal_deg":{"median":0.5,"p95":2}}"#
            )
            .replacing("MISS", with: #"{"frames":0,"screen_px":null,"direction_deg":null}"#)
    }

    private func read(_ json: String) async throws -> AccuracyReport {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(json.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        guard case .accuracy(let result) = try await WorkspaceReport.read(url) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return result
    }

    @Test func mapAndMissingTargets() async throws {
        let result = try await read(report)
        let session = try #require(result.sessions?.first)
        let first = session.targets[0]
        #expect(first.value(.binocular, .direction, p95: true) == 3)
        #expect(first.value(.binocular, .horizontal, p95: false) == 0.5)
        #expect(first.value(.left, .screen, p95: true) == 160)
        #expect(first.estimate(.right, display: [2000, 1000]) == CGPoint(x: 0.3, y: 0.65))
        #expect(first.estimate(.binocular, display: [2000, 1000]) == nil)
        #expect(first.right.jitterPx?.horizontal?.median == 0)
        #expect(first.left.diagnostic?["horizontal"] == "within half budget")
        #expect(session.targets[1].value(.right, .coverage, p95: false) == 0)
        #expect(session.targets[1].value(.right, .screen, p95: false) == nil)
        #expect(session.ranked(.right, .coverage, p95: false) == [1, 0])
        #expect(session.ranked(.right, .screen, p95: false) == [0, 1])
        #expect(session.fixations.last?.binocular.frames == 0)
        #expect(result.pooled.eligibleFrames == 3)
    }

    @MainActor @Test func accuracyExport() async throws {
        let input = try await read(report)
        let book = ReportBook.accuracy(input, eye: .right, metric: .direction, p95: true)
        #expect(book.pages.contains { $0.figure != nil && $0.heading.contains("Direction P95") })
        let bytes = try await book.data(.csv, page: 0)
        let text = try #require(String(data: bytes, encoding: .utf8))
        #expect(text.contains("Original / Both eyes"))
        #expect(text.contains("\"P95 °\",\"3.0\""))
        #expect(text.contains("\"Med px\",\"\""))
    }

    @Test func noGeometry() async throws {
        let pixels = report.replacing("[500,250,600,0,0,64]", with: "null")
            .replacing(#"{"median":1,"p95":3}"#, with: "null")
            .replacing(#"{"median":0.5,"p95":2}"#, with: "null")
        let result = try await read(pixels)
        let session = try #require(result.sessions?.first)
        #expect(session.overall.value(.binocular, .direction, p95: false) == nil)
        #expect(session.overall.value(.binocular, .screen, p95: true) == 165)
        #expect(session.overall.value(.binocular, .coverage, p95: false) == 200.0 / 3)
    }

    private func checkStudyReports(_ result: AccuracyReport, mapped: String) async throws {
        #expect(result.additionalInputs(from: result).isEmpty)
        let other = mapped.replacing(#""held""#, with: #""second""#)
        let compatible = try await read(other)
        #expect(result.additionalInputs(from: compatible).map(\.session) == ["second"])
        let different = try await read(other.replacing("[2000,1000]", with: "[1920,1080]"))
        #expect(result.additionalInputs(from: different).isEmpty)
    }

    @Test func detectedMovements() async throws {
        let event = """
            {"kind":"fixation","start":0,"end":0.1,"first":0,"last":3,"center":[50,20],
            "origin":[50,20],"destination":[50,20],"spread":0,"peak":0}
            """
        let data = report.replacing(#""instrument":true"#, with: #""instrument":false"#)
            .replacing(
                #""overall":"#,
                with: """
                    "gaze_events":{"frames":5,"paired":4,"duration":0.14,"items":[\(event)]},"overall":
                    """)
        let points = ["0", "0.03", "0.07", "0.1"].map {
            #"{"time":\#($0),"reset":false,"right":[0.1,0.3],"left":[0.5,0.4]}"#
        }
        let trace = (points + [#"{"time":0.14,"reset":true}"#]).joined(separator: ",")
        let mapped = data.replacing(#""items":"#, with: #""trace":[\#(trace)],"items":"#)
        let result = try await read(mapped)
        #expect(result.sessions?.first?.gazeEvents?.trace?.count == 5)
        try await checkStudyReports(result, mapped: mapped)
        for invalid in [
            mapped.replacing(trace, with: points[0]),
            mapped.replacing(#""time":0.07"#, with: #""time":0.03"#),
            mapped.replacing(#""time":0.1,"#, with: #""time":0.11,"#),
            mapped.replacing(#""time":0.14"#, with: #""time":0.15"#),
            mapped.replacing(#""left":[0.5,0.4]"#, with: #""left":null"#),
        ] {
            await #expect(throws: (any Error).self) { try await read(invalid) }
        }
        let decoded = try await read(data)
        #expect(decoded.sessions?.first?.gazeEvents?.items.first?.kind == .fixation)
        for invalid in [
            data.replacing(#""paired":4"#, with: #""paired":3"#),
            data.replacing(#""last":3"#, with: #""last":5"#),
            data.replacing(event, with: event + "," + event),
            data.replacing(#""instrument":false"#, with: #""instrument":true"#),
        ] {
            await #expect(throws: (any Error).self) { try await read(invalid) }
        }
    }

    @Test func smoothingComparison() async throws {
        var object = try #require(JSONSerialization.jsonObject(with: Data(report.utf8)) as? [String: Any])
        object["instrument"] = false
        var group = try #require(object["pooled"] as? [String: Any])
        func input() throws -> String {
            object["stabilization"] = ["mode": "steady", "pooled": group]
            let bytes = try JSONSerialization.data(withJSONObject: object)
            return try #require(String(data: bytes, encoding: .utf8))
        }
        let decoded = try await read(input())
        #expect(decoded.stabilization?.mode == .steady)
        group["eligible_frames"] = 4
        let invalid = try input()
        await #expect(throws: (any Error).self) { try await read(invalid) }
    }

    @Test func sameFrameBaseline() async throws {
        var object = try #require(JSONSerialization.jsonObject(with: Data(report.utf8)) as? [String: Any])
        object["instrument"] = false
        var baseline = try #require(object["pooled"] as? [String: Any])
        object["fixed_baseline"] = baseline
        let input = try JSONSerialization.data(withJSONObject: object)
        let decoded = try await read(#require(String(data: input, encoding: .utf8)))
        #expect(decoded.fixedBaseline?.binocular.frames == 2)
        baseline["eligible_frames"] = 4
        object["fixed_baseline"] = baseline
        let changed = try JSONSerialization.data(withJSONObject: object)
        let invalid = try #require(String(data: changed, encoding: .utf8))
        await #expect(throws: (any Error).self) { try await read(invalid) }
    }

    @Test func corruptReport() async {
        for (before, after) in [
            ("2000,1000", "0,1000"), ("0.25,0.75", "0.25,2"), ("100,-100", "100"),
            ("2026-09-02", "2026-09-01"), ("500,250,600", "500,250,0"),
            (#""index":1"#, #""index":0"#), (#""p95":165"#, #""p95":1"#),
            (#""eligible_frames":3"#, #""eligible_frames":4"#),
            (#""frames":0"#, #""frames":2"#), ("0.75,0.25", "0.25,0.75"),
            ("[500,250,600,0,0,64]", "null"),
        ] {
            await #expect(throws: (any Error).self) { try await read(report.replacing(before, with: after)) }
        }
    }
}

extension AccuracyTests {
    private func conditions(_ id: String, light: String = "day", yaw: Int = 0) -> String {
        let pose = """
            "position":"desk","distance_mm":600,"placement":{"source":"measured","x":0,"y":0,"z":0,
            "yaw":\(yaw),"pitch":0,"roll":0}
            """
        let metadata = """
            "instrument":false,"method":"fixed_head_affine_iris_uv","camera":"cam",
            "comparison_key":"\(String(repeating: "a", count: 64))"
            """
        return report.replacing(#""instrument":true"#, with: metadata)
            .replacing(
                #""session":"fit""#,
                with: """
                    "session":"map-\(yaw)","scenario":"grid","split":"train",\(pose)
                    """
            )
            .replacing(
                #""session":"held""#,
                with: """
                    "session":"\(id)","lighting":"\(light)","split":"evaluator",\(pose),
                    "measured_light":{"scene":{"mean":140,"count":5},"face":{"mean":120,"count":4}}
                    """)
    }

    @Test func compareConditions() async throws {
        let one = try await read(conditions("a"))
        var data = try AccuracyConditions(one)
        let second = conditions("b").replacing(#""median":150"#, with: #""median":100"#)
        try data.append(AccuracyConditions(try await read(second)))
        try data.append(AccuracyConditions(try await read(conditions("c", light: "lamp"))))
        try data.append(AccuracyConditions(try await read(conditions("d", yaw: 20))))
        var selection = AccuracyConditions.Selection(scenario: "grid")
        let rows = data.rows(selection)
        try #require(rows.count == 3)
        #expect(rows[0].days == 1 && rows[0].measured == 2)
        #expect(rows[0].value == 125 && rows[0].face == 120)
        #expect(rows[0].frames == 4 && rows[0].eligible == 6)
        #expect(rows[1].delta(from: rows[0]) == 25)
        selection.axis = .angle
        #expect(selection.includes(rows[2].id, relativeTo: rows[0].id))
        #expect(!selection.includes(rows[1].id, relativeTo: rows[0].id))
        selection.axis = .light
        #expect(!selection.includes(rows[2].id, relativeTo: rows[0].id))
        #expect(selection.includes(rows[1].id, relativeTo: rows[0].id))
        selection.separateSessions = true
        let separate = data.rows(selection)
        #expect(separate.count == 4 && separate[1].value == 100)
        selection.separateSessions = false
        selection.metric = .direction
        selection.p95 = true
        #expect(data.rows(selection).first?.value == 3)
        selection.pose = "absent"
        #expect(data.rows(selection).first?.value == nil)
        #expect(data.rows(selection).first?.coverage == nil)
    }

    @Test func comparisonGuards() async throws {
        let one = try await read(conditions("a"))
        var data = try AccuracyConditions(one)
        #expect(throws: LocalFailure.self) { try data.append(AccuracyConditions(one)) }
        for bad in [
            conditions("b").replacing("cam\"", with: "other\""),
            conditions("b").replacing("2026-09-01", with: "2026-09-02").replacing(
                "2026-09-02\",\"scenario", with: "2026-09-03\",\"scenario"),
            conditions("b").replacing("2000,1000", with: "1000,500"),
        ] {
            let other = try await read(bad)
            #expect(throws: LocalFailure.self) { try data.append(AccuracyConditions(other)) }
        }
        #expect(data.entries.count == 1)
        for bad in [
            conditions("a").replacing("evaluator", with: "test"),
            conditions("a").replacing("120", with: "270"),
        ] {
            await #expect(throws: (any Error).self) { try await read(bad) }
        }
    }

    @MainActor @Test func conditionExport() async throws {
        var data = try AccuracyConditions(try await read(conditions("a")))
        try data.append(AccuracyConditions(try await read(conditions("b", light: "lamp"))))
        let selection = AccuracyConditions.Selection(scenario: "grid")
        let rows = data.rows(selection)
        let base = try #require(rows.first)
        let book = ReportBook.conditions(data, rows: rows, base: base, selection: selection)
        let csv = try await book.data(.csv, page: 0)
        let text = try #require(String(data: csv, encoding: .utf8))
        #expect(text.contains("lamp") && text.contains("120.0") && text.contains("map-0"))
        let content = ConditionScores(rows: rows, base: base, selection: selection)
            .padding().frame(width: 420).background(Color(nsColor: .windowBackgroundColor))
        let image = try #require(ImageRenderer(content: content).cgImage)
        #expect(image.height > 180)
        let pdf = try await book.data(.pdf, page: 0)
        let png = try await book.data(.png, page: 0)
        #expect(pdf.starts(with: Data("%PDF".utf8)))
        #expect(png.starts(with: [137, 80, 78, 71]))
    }
}
