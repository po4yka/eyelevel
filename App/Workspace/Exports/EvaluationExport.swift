import SwiftUI

extension ReportBook {
    static func recording(_ report: RecordingReport) -> Self {
        var book = Self("Recording")
        let context =
            "\(report.sessionID) · \(report.scenario.name.rawValue) · \(report.scenario.split) · \(report.started)"
        book.add(
            report.usable ? "Capture verified" : "Capture failed verification", context,
            ["Capture", "Duration (s)", "Frames", "Eligible", "Failed", "Dropped", "Gaps", "Changes"],
            [
                [
                    "All steps", number(report.duration), String(report.frames), String(report.eligibleFrames),
                    String(report.failed), String(report.dropped), String(report.gaps), String(report.changes),
                ]
            ])
        book.add(
            "Recording steps", context, ["Source index", "Outcome", "Frames", "Eligible", "First (s)", "Last (s)"],
            report.visits.map {
                [
                    String($0.sourceIndex), $0.outcome.rawValue, String($0.frames),
                    String(report.usable ? $0.eligible : 0), number($0.first), number($0.last),
                ]
            })
        return book
    }

    static func coverage(_ setup: CoverageSetup, group: CoverageGroup) -> Self {
        var book = Self("Dataset coverage")
        let context =
            "\(setup.setup ?? "Unspecified setup") · \(group.scenario.rawValue) · \(group.split) · \(group.lighting ?? "Any light")"
        let heading = "\(group.coveredCells) of \(group.cells.count) cells complete"
        let spatial = Dictionary(grouping: group.cells.filter { $0.target != nil }) { $0.task + " / " + $0.pose }
        for key in spatial.keys.sorted() {
            guard let cells = spatial[key] else { continue }
            let met = cells.count { $0.status == .complete }
            let partial = cells.count { $0.status == .partial }
            book.add(
                "Coverage · " + key, context + "\nVisits · teal met, amber partial, gray missing",
                ["Goal", "Complete", "Partial", "Missing", "Visits required", "Days required"],
                [
                    [
                        key, String(met), String(partial), String(cells.count - met - partial), String(group.visits),
                        String(group.days),
                    ]
                ],
                figure: AnyView(CoverageFigure(cells: cells)))
        }
        book.add(
            heading, context + "\nTargets use normalized screen coordinates.",
            ["Task / pose", "X", "Y", "Visits", "Need visits", "Need days", "Frames", "Seconds"],
            group.cells.enumerated().map { i, cell in
                [
                    "#\(i + 1) · \(cell.task) / \(cell.pose)", number(cell.target?.first), number(cell.target?.last),
                    String(cell.visits), String(cell.missingVisits), String(cell.missingDays), String(cell.frames),
                    number(cell.seconds),
                ]
            })
        return book
    }

    static func accuracy(
        _ report: AccuracyReport, eye: GazeTrace.Eye = .binocular, metric: AccuracyReport.Metric = .screen,
        p95: Bool = false
    ) -> Self {
        var book = Self("Gaze accuracy")
        let method = report.instrument ? "Instrument check" : "Personal evaluation"
        let context = method + " · " + (report.fit.map { "Fit \($0.session) · \($0.day)" } ?? "Pooled results")
        book.scores("All sessions", context, groups: [("Original", report.pooled)])
        if let baseline = report.fixedBaseline {
            book.scores("Fixed head baseline", context, groups: [("Baseline", baseline)])
        }
        if let smooth = report.stabilization {
            book.scores("Stabilized gaze", context, groups: [(smooth.mode.rawValue, smooth.pooled)])
        }
        for item in report.sessions ?? [] {
            let detail = "\(item.day) · \(item.scenario) · \(item.session)"
            let poses = item.poses.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
            book.scores("Session and head poses", detail, groups: [("Overall", item.overall)] + poses)
            guard !item.targets.isEmpty, let display = report.displayPixels else { continue }
            let targets = item.targets.enumerated().map { index, target in
                let position = (target.target ?? []).map { String(format: "%.4f", $0) }.joined(separator: ", ")
                return ("#\(index+1) · " + position, target)
            }
            let statistic = metric == .coverage ? "" : (p95 ? " P95" : " median")
            book.add(
                "Target map · \(metric.rawValue)\(statistic) (\(metric.unit))",
                detail + "\n\(eye.rawValue) · target number and value · dash indicates missing data",
                ["Display", "Width (px)", "Height (px)", "Targets"],
                [["Screen", String(display[0]), String(display[1]), String(targets.count)]],
                figure: AnyView(
                    TargetFigure(
                        targets: item.targets, eye: eye, metric: metric, p95: p95,
                        aspect: Double(display[0]) / Double(display[1]))))
            book.scores("Target errors · normalized X, Y", detail, groups: targets)
        }
        return book
    }

    private mutating func scores(_ heading: String, _ detail: String, groups: [(String, AccuracyReport.Group)]) {
        var rows = [[String]]()
        for (label, group) in groups {
            for eye in AccuracyReport.Eye.allCases {
                let score = group.score(eye)
                rows.append([
                    label + " / " + eye.rawValue, String(group.eligibleFrames), String(score.frames),
                    Self.number(group.value(eye, .coverage, p95: false)),
                    Self.number(score.screenPx?.median), Self.number(score.screenPx?.p95),
                    Self.number(score.directionDeg?.median), Self.number(score.directionDeg?.p95),
                ])
            }
        }
        add(
            heading, detail, ["Group / eye", "Eligible", "Frames", "Cover %", "Med px", "P95 px", "Med °", "P95 °"],
            rows)
        var axes = [[String]]()
        for (label, group) in groups {
            for eye in AccuracyReport.Eye.allCases {
                let score = group.score(eye)
                guard score.horizontalDeg != nil || score.verticalDeg != nil else { continue }
                axes.append([
                    label + " / " + eye.rawValue, Self.number(score.horizontalDeg?.median),
                    Self.number(score.horizontalDeg?.p95), Self.number(score.verticalDeg?.median),
                    Self.number(score.verticalDeg?.p95),
                ])
            }
        }
        if !axes.isEmpty {
            add(heading + " · axes", detail, ["Group / eye", "X median °", "X P95 °", "Y median °", "Y P95 °"], axes)
        }
    }
}

private struct TargetFigure: View {
    let targets: [AccuracyReport.Group]
    let eye: GazeTrace.Eye
    let metric: AccuracyReport.Metric
    let p95: Bool
    let aspect: Double

    var body: some View {
        Canvas { context, size in
            context.fill(
                Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.06, green: 0.13, blue: 0.22)))
            for (i, target) in targets.enumerated() {
                guard let xy = target.target else { continue }
                let x = xy[0] * size.width
                let y = xy[1] * size.height
                let value = target.value(eye, metric, p95: p95)
                let dot = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                context.fill(Path(ellipseIn: dot), with: .color(value == nil ? .orange : .cyan))
                let label = "#\(i + 1) · " + (value.map { String(format: "%.1f", $0) } ?? "—")
                context.draw(
                    Text(label).font(.system(size: 11)).foregroundColor(.white),
                    at: CGPoint(x: min(size.width - 34, max(34, x)), y: y < 22 ? y + 13 : y - 13))
            }
        }.aspectRatio(aspect, contentMode: .fit)
    }
}

private struct CoverageFigure: View {
    let cells: [CoverageCell]
    var body: some View {
        Canvas { context, size in
            for cell in cells {
                guard let xy = cell.target else { continue }
                let center = CGPoint(
                    x: min(size.width - 14, max(14, xy[0] * size.width)),
                    y: min(size.height - 14, max(14, xy[1] * size.height)))
                let box = CGRect(origin: center, size: .zero).insetBy(dx: -14, dy: -14)
                let color: Color =
                    switch cell.status {
                    case .complete: .teal
                    case .partial: .orange
                    case .missing: .gray
                    }
                context.fill(Path(ellipseIn: box), with: .color(color.opacity(0.28)))
                context.draw(Text(String(cell.visits)).font(.system(size: 12, weight: .semibold)), at: center)
            }
        }.aspectRatio(16.0 / 9.0, contentMode: .fit)
    }
}
