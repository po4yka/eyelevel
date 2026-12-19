import Foundation
import SwiftUI
import Testing

extension AccuracyTests {
    private func assessed(_ id: String, yaw: Int, error: Double, day: Int = 2, frames: Int = 95) async throws
        -> AccuracyConditions
    {
        try AccuracyConditions(try await read(assessmentJSON(id, yaw: yaw, error: error, day: day, frames: frames)))
    }

    private func assessmentJSON(_ id: String, yaw: Int, error: Double, day: Int = 2, frames: Int = 95) throws -> String
    {
        let input = conditions(id, light: yaw == 0 ? "window" : "lamp", yaw: yaw)
            .replacing("2026-09-02", with: "2026-09-0\(day)")
        let header = try #require(input.components(separatedBy: #""overall":"#).first)
        func result(_ count: Int) -> String {
            """
            {"frames":\(count),"direction_deg":{"median":\(error/2),"p95":\(error)},
            "screen_px":{"median":\(error*10),"p95":\(error*20)}}
            """
        }
        func group(_ n: Int, eligible: Int, extra: String = "") -> String {
            """
            {\(extra)"eligible_frames":\(eligible),"binocular":\(result(n)),"right":\(result(n)),"left":\(result(n))}
            """
        }
        let overall = group(frames, eligible: 100)
        let pooled = try #require(header.range(of: #""pooled":"#))
        let sessions = try #require(header.range(of: #""sessions":"#))
        let start = header[..<pooled.upperBound] + overall + "," + header[sessions.lowerBound...]
        var targets = [String]()
        var visits = [String]()
        for index in 0..<4 {
            let target = #""target":[0.\#(index+2),0.5],"#
            let count = frames / 4 + (index < frames % 4 ? 1 : 0)
            targets.append(group(count, eligible: 25, extra: target))
            visits.append(
                """
                {"index":\(index),"pose":"level",\(target)"binocular":\(result(count))}
                """)
        }
        let json = """
            \(start)"overall":\(overall),"poses":{"level":\(overall)},
            "targets":[\(targets.joined(separator: ","))],"fixations":[\(visits.joined(separator: ","))]}]}
            """
        return json
    }

    @Test func recommendationPixels() async throws {
        func pixels(_ yaw: Int, _ error: Double) async throws -> AccuracyConditions {
            let input = try assessmentJSON("s\(yaw)", yaw: yaw, error: error)
                .replacing("[500,250,600,0,0,64]", with: "null")
                .replacing(#""direction_deg":{"median":\#(error/2),"p95":\#(error)},"#, with: "")
            return try AccuracyConditions(try await read(input))
        }
        var data = try await pixels(0, 3)
        try data.append(try await pixels(15, 1))
        let selection = AccuracyConditions.Selection(scenario: "grid")
        let base = try #require(data.rows(selection).first)
        let advice = AccuracyRecommendation(study: data, selection: selection, base: base)
        #expect(advice.metric == .screen && advice.best?.p95 == 20)
    }

    @Test func recommendationTargets() async throws {
        var data = try await assessed("front", yaw: 0, error: 3)
        let input = try assessmentJSON("other", yaw: 15, error: 1)
            .replacing("[0.2,0.5]", with: "[0.2,0.6]")
        try data.append(try AccuracyConditions(try await read(input)))
        let selection = AccuracyConditions.Selection(scenario: "grid")
        let base = try #require(data.rows(selection).first)
        let advice = AccuracyRecommendation(study: data, selection: selection, base: base)
        #expect(advice.reason == .layout && advice.best == nil)
    }

    @Test func recommendationGuardrails() async throws {
        var data = try await assessed("front", yaw: 0, error: 3)
        var selection = AccuracyConditions.Selection(scenario: "grid")
        let base = try #require(data.rows(selection).first)
        func advice() -> AccuracyRecommendation { .init(study: data, selection: selection, base: base) }
        #expect(advice().reason == .single)
        try data.append(try await assessed("missing", yaw: 30, error: 0.2, frames: 94))
        #expect(advice().best == nil && advice().excluded.first?.reason == .coverage)
        try data.append(try await assessed("side", yaw: 15, error: 2))
        #expect(advice().best?.p95 == 2 && advice().provisional)
        selection.axis = .light
        #expect(advice().best == nil)
        selection.axis = .both
        selection.separateSessions = true
        selection.eye = .left
        selection.metric = .coverage
        try data.append(try await assessed("side2", yaw: 15, error: 4, day: 3))
        try data.append(try await assessed("front2", yaw: 0, error: 1, day: 3))
        #expect(!advice().provisional && advice().best?.row.id == base.id)
        try data.append(try await assessed("tie", yaw: -15, error: 3))
        #expect(advice().reason == .tie && advice().best == nil)
        selection.pose = "missing"
        #expect(advice().best == nil && advice().excluded.allSatisfy { $0.reason == .sparse })
    }

    @MainActor @Test func recommendationHandoff() async throws {
        var data = try await assessed("a", yaw: 0, error: 3)
        try data.append(try await assessed("b", yaw: 15, error: 1.5))
        let selection = AccuracyConditions.Selection(scenario: "grid")
        let rows = data.rows(selection)
        let base = try #require(rows.first)
        let advice = AccuracyRecommendation(study: data, selection: selection, base: base)
        let best = try #require(advice.best)
        #expect(best.coverage == 95 && best.row.face == 120)
        #expect(advice.adjustment?.contains("+15.0") == true)
        let wizard = RecordingWizard()
        wizard.prepareRecommendation(best, cameraID: "", root: nil)
        #expect(wizard.stage == .setup && wizard.hasDraft && !wizard.busy)
        #expect(wizard.setup.placement?.yaw == 15 && wizard.setup.position == "desk")
        #expect(wizard.setup.lighting == "lamp" && wizard.setup.distance == "600.0")
        #expect(wizard.setup.plan.split == "evaluator" && wizard.setup.sources.isEmpty && !wizard.setup.recordScreen)
        let book = ReportBook.conditions(data, rows: rows, base: base, selection: selection)
        let bytes = try await book.data(.csv, page: 0)
        let csv = try #require(String(data: bytes, encoding: .utf8))
        #expect(csv.contains("Max P95"))
        #expect(wizard.recommendedBrightness == 120)
        wizard.setup.lighting = "other"
        #expect(wizard.recommendedBrightness == nil)
        let content = AccuracyAdvice(advice: advice, prepare: { _ in }).padding().frame(width: 380)
            .background(Color(nsColor: .windowBackgroundColor))
        let image = try #require(ImageRenderer(content: content).cgImage)
        #expect(image.width == 380 && image.height > 180)
    }
}
