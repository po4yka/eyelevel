import Foundation

/// Use only the original paired estimates from a validated personal comparison.
struct AccuracyRecommendation {
    typealias Row = AccuracyConditions.Row
    struct Target: Hashable {
        let pose: String
        let point: [Double]
    }

    enum Reason: String, Error {
        case missing = "Record the camera position and lighting label."
        case sparse = "Repeat with at least 3 targets and 30 frames with both eyes."
        case coverage = "Check visibility of both eyes and repeat the assessment."
        case layout = "Use the same targets and head poses for every setup."
        case tie = "No clear winner. Repeat the assessment on another day."
        case single = "Compare at least two different setups."
    }

    struct Candidate {
        let row: Row
        let median, p95, coverage: Double
        let days: Set<String>
        let targets: [Target: Int]

        init(_ row: Row, metric: AccuracyReport.Metric, pose: String?) throws(Reason) {
            guard row.id.unknown == nil else { throw Reason.missing }
            var layout: [Target: Int]?
            var tail = 0.0
            var center = 0.0
            var minimum = 100.0
            for entry in row.entries {
                let selected = entry.targets.filter { pose == nil || $0.key.pose == pose }
                guard let group = pose.map({ entry.poses[$0] }) ?? entry.overall,
                    let stats = group.binocular.stats(metric),
                    let coverage = group.value(.binocular, .coverage, p95: false),
                    Set(selected.keys.map(\.point)).count >= 3, group.binocular.frames >= 30
                else { throw Reason.sparse }
                guard coverage >= 95 else { throw Reason.coverage }
                if let layout, layout != selected { throw Reason.layout }
                layout = selected
                tail = max(tail, stats.p95)
                center = max(center, stats.median)
                minimum = min(minimum, coverage)
            }
            guard let layout else { throw Reason.sparse }
            self.row = row
            median = center
            p95 = tail
            coverage = minimum
            days = Set(row.entries.map(\.day))
            targets = layout
        }
    }

    struct Exclusion {
        let label: String
        let reason: Reason
    }

    let reference: Row
    let metric: AccuracyReport.Metric
    private(set) var ranked = [Candidate]()
    private(set) var excluded = [Exclusion]()
    private(set) var reason: Reason?
    var best: Candidate? { reason == nil ? ranked.first : nil }
    var provisional: Bool { ranked.contains { $0.days.count < 2 } }

    init(study: AccuracyConditions, selection: AccuracyConditions.Selection, base: Row) {
        reference = base
        metric = study.geometry == nil ? .screen : .direction
        var grouped = selection
        grouped.separateSessions = false
        guard let referenceKey = base.entries.first?.key else {
            reason = .single
            return
        }
        let conditions = study.rows(grouped).filter { selection.includes($0.id, relativeTo: referenceKey) }
        for row in conditions {
            do {
                let candidate = try Candidate(row, metric: metric, pose: selection.pose)
                ranked.append(candidate)
            } catch let issue {
                excluded.append(Exclusion(label: row.label, reason: issue))
            }
        }
        guard ranked.count >= 2 else {
            reason = .single
            return
        }
        guard ranked.allSatisfy({ $0.targets == ranked[0].targets }) else {
            reason = .layout
            return
        }
        ranked.sort { $0.p95 < $1.p95 }
        if ranked[1].p95 - ranked[0].p95 < 0.01 { reason = .tie }
    }
}

extension AccuracyRecommendation {
    var title: String {
        if let reason { return AppText.text(reason.rawValue) }
        return AppText.text(provisional ? "Preliminary recommendation" : "Recommended setup")
    }

    var evidence: String {
        guard let best else { return "" }
        return AppText.format(
            "Worst session P95 %@ · Highest median %@ · Minimum coverage %@",
            metric.format(best.p95), metric.format(best.median), AccuracyReport.Metric.coverage.format(best.coverage))
    }

    var adjustment: String? {
        guard let best, let from = reference.entries.first, let to = best.row.entries.first else { return nil }
        if from.key == to.key { return AppText.text("Keep the reference setup.") }
        var changes = [String]()
        if let old = from.placement, let new = to.placement, old.components != new.components {
            changes.append(
                AppText.format(
                    "From reference · Δ XYZ %+.1f / %+.1f / %+.1f mm",
                    new.x - old.x, new.y - old.y, new.z - old.z))
            changes.append(
                AppText.format(
                    "Δ yaw %+.1f° · pitch %+.1f° · roll %+.1f°",
                    new.yaw - old.yaw, new.pitch - old.pitch, new.roll - old.roll))
        }
        if let label = to.key.lighting, label != from.key.lighting {
            changes.append(AppText.format("Use lighting “%@”.", label))
        }
        return changes.isEmpty ? nil : changes.joined(separator: "\n")
    }

    var advantage: String {
        guard let best else { return "" }
        return AppText.format(
            "P95 advantage %@ over %@",
            metric.format(ranked[1].p95 - best.p95), ranked[1].row.label)
    }
}

extension RecordingWizard {
    func prepareRecommendation(_ choice: AccuracyRecommendation.Candidate, cameraID: String, root: URL?) {
        guard !busy, let entry = choice.row.entries.first, let name = RecordingScenario.Name(rawValue: entry.scenario),
            name.splits.contains("evaluator")
        else { return }
        configure(SessionPlan(name: name, split: "evaluator"), cameraID: cameraID, next: nil)
        setup.root = root
        setup.position = entry.key.position ?? ""
        setup.placement = entry.placement
        setup.distance = entry.key.distance.map { String($0) } ?? ""
        setup.lighting = entry.key.lighting ?? ""
        if let mean = choice.row.face { lightGoal = (PositionGuide.Setup(setup), mean) }
        problem =
            "Check the camera, format and conditions. Select the lens profile and screen geometry again if needed."
    }
}
