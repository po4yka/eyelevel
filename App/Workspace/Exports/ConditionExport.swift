import SwiftUI

extension ReportBook {
    static func conditions(
        _ study: AccuracyConditions, rows: [AccuracyConditions.Row],
        base: AccuracyConditions.Row, selection: AccuracyConditions.Selection
    ) -> Self {
        var book = Self("Tracking accuracy by condition")
        let stat = selection.metric == .coverage ? "pooled" : (selection.p95 ? "mean P95" : "mean median")
        let metric = "\(selection.metric.rawValue) · \(stat) · \(selection.metric.unit)"
        let context =
            "\(selection.scenario) · \(selection.pose ?? "All poses") · \(selection.eye.rawValue) · \(study.method)"
        let unit = selection.metric == .coverage ? "pp" : selection.metric.unit
        let reference = (rows.firstIndex { $0.id == base.id } ?? 0) + 1
        let values = rows.enumerated().map { index, row in
            [
                "#\(index + 1) · \(row.id.position ?? "—") · \(row.id.lighting ?? "—")",
                number(row.value), number(row.delta(from: base)), number(row.coverage), String(row.frames),
                String(row.eligible), String(row.measured), String(row.entries.count), String(row.days),
            ]
        }
        book.add(
            metric, context + "\nOriginal scores · Difference from #\(reference) · \(selection.axis.rawValue)",
            ["Condition", "Value", "Δ " + unit, "Cover %", "Frames", "Eligible", "Scored", "Sessions", "Days"], values)
        for (index, row) in rows.enumerated() {
            let heading = "Condition #\(index + 1)"
            book.addCondition(
                row, heading: heading, description: (metric, context), selection: selection, study: study)
        }
        book.addRecommendation(.init(study: study, selection: selection, base: base))
        return book
    }

    private mutating func addCondition(
        _ row: AccuracyConditions.Row, heading: String, description: (String, String),
        selection: AccuracyConditions.Selection, study: AccuracyConditions
    ) {
        let (metric, context) = description
        let number = Self.number
        let pose = row.entries.first?.placement
        add(
            heading, row.label,
            ["Position", "Source", "X mm", "Y mm", "Z mm", "Yaw °", "Pitch °", "Roll °", "Dist mm"],
            [
                [
                    row.id.position ?? "", pose?.source.rawValue ?? "", number(pose?.x), number(pose?.y),
                    number(pose?.z), number(pose?.yaw), number(pose?.pitch), number(pose?.roll),
                    number(row.id.distance),
                ]
            ])
        add(
            heading + " · " + metric, context,
            ["Evaluation session", "Day", "Value", "Cover %", "Lighting", "Face", "Scene"],
            row.entries.map { entry in
                let group = selection.pose.map { entry.poses[$0] } ?? entry.overall
                return [
                    entry.session, entry.day,
                    number(group?.value(selection.eye, selection.metric, p95: selection.p95)),
                    number(group?.value(selection.eye, .coverage, p95: false)), entry.key.lighting ?? "",
                    number(entry.light?.face?.mean), number(entry.light?.scene.mean),
                ]
            })
        add(
            heading + " · Calibration", "Camera " + study.camera,
            ["Evaluation session", "Fit session", "Fit day", "Fit lighting", "Fit scenario"],
            row.entries.map { [$0.session, $0.fit, $0.fitDay, $0.fitLighting ?? "", study.trainingScenario] })
    }
}
