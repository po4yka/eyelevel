import SwiftUI

extension ReportBook {
    static func map(
        _ plot: GazePlot, session: String, samples: ArraySlice<GazeTrace.Sample>,
        events: [GazeEvent], areas: [GazeArea]
    ) -> Self {
        var book = Self("Gaze map")
        book.track = Track(eye: plot.eye, samples: samples)
        let start = samples.first?.time ?? 0
        let end = samples.last?.time ?? start
        let trace = plot.trace
        let eye = plot.eye
        let detail = "\(session) · \(eye.rawValue) · before smoothing"
        let legend =
            plot.mode == .path
            ? "Cyan to yellow · start to end"
            : "Blue to red · zero to local peak" + (plot.mode == .both ? "   /   Ring to dot · start to end" : "")
        book.add(
            plot.mode.rawValue + " · " + eye.rawValue, detail + "\n" + legend,
            ["Interval", "Start (s)", "End (s)", "Observed (s)", "Missing", "Off screen", "Radius (%)"],
            [
                [
                    "Frames \(samples.startIndex)–\(samples.endIndex - 1)", number(start), number(end),
                    number(trace.seconds),
                    String(trace.missing), String(trace.offscreen), plot.mode == .path ? "" : number(plot.radius * 100),
                ]
            ],
            figure: AnyView(MapFigure(plot: plot, areas: areas)))
        if !areas.isEmpty {
            book.layout(areas, detail: detail)
            let distribution = GazeDistribution(trace, areas: areas, start: start, events: events)
            book.summary(distribution, areas: areas, detail: detail)
        }
        book.movements(events, session: session, samples: samples)
        return book
    }

    private mutating func movements(_ events: [GazeEvent], session: String, samples: ArraySlice<GazeTrace.Sample>) {
        guard let start = samples.first?.time, let end = samples.last?.time, end > start else { return }
        let movements = events.filter { $0.start < end && $0.end > start }
        if !movements.isEmpty {
            add(
                "Eye movements · clipped to selection", session + " · binocular detector",
                ["Movement", "Start (s)", "End (s)", "First frame", "Last frame"],
                movements.enumerated().map { i, event in
                    [
                        "#\(i + 1) · \(event.kind.rawValue)", Self.number(max(event.start, start)),
                        Self.number(min(event.end, end)),
                        String(max(event.first, samples.startIndex)), String(min(event.last, samples.endIndex - 1)),
                    ]
                })
        }
    }

    private static func name(_ i: Int, _ areas: [GazeArea]) -> String {
        i == areas.count ? "Outside" : "\(i + 1) · \(areas[i].name)"
    }

    private mutating func layout(_ areas: [GazeArea], detail: String) {
        add(
            "Areas in priority order", detail + "\nNormalized display coordinates · top left origin",
            ["Area", "Shape", "X", "Y", "Width", "Height"],
            areas.indices.map { i in
                let box = areas[i].bounds
                return [
                    Self.name(i, areas), areas[i].shape.rawValue, Self.number(box.minX), Self.number(box.minY),
                    Self.number(box.width), Self.number(box.height),
                ]
            })
    }

    private mutating func summary(_ stats: GazeDistribution, areas: [GazeArea], detail: String) {
        let rows = stats.rows.enumerated().map { i, row in
            let name = Self.name(i, areas)
            guard stats.total > 0 else { return [name, "", "", "", "", "", ""] }
            return [
                name, Self.number(row.seconds), Self.number(row.share * 100),
                String(row.visits), Self.number(row.first), String(row.fixations), Self.number(row.fixedSeconds),
            ]
        }
        add(
            "Gaze distribution",
            detail + "\nShares use observed screen time. First visit is relative to the selection.",
            ["Area", "Dwell (s)", "Share (%)", "Visits", "First (s)", "Fixations", "Fixed (s)"], rows)
        var links = [[String]]()
        for source in stats.rows.indices {
            for target in stats.rows.indices where stats.transitions[source][target] > 0 {
                links.append([
                    Self.name(source, areas), Self.name(target, areas), String(stats.transitions[source][target]),
                ])
            }
        }
        if !links.isEmpty { add("Observed transitions", detail, ["From", "To", "Count"], links) }
    }

    static func comparison(_ study: AreaStudy, first: Int, second: Int, area: Int, metric: AreaStudy.Metric) -> Self {
        var book = Self("Session comparison")
        let a = study.sessions[first]
        let b = study.sessions[second]
        let detail = "A · \(a.day) · \(a.session)   /   \(study.eye)\nB · \(b.day) · \(b.session)"
        let headers = ["Area", "A", "B", metric == .share ? "B − A (pp)" : "B − A"]
        if first != second {
            book.add(
                metric.rawValue, detail, headers,
                (0...study.areas.count).map { i in
                    [
                        name(i, study.areas), number(metric.value(a, at: i)), number(metric.value(b, at: i)),
                        number(metric.delta(a, b, at: i)),
                    ]
                })
        }
        let title = name(area, study.areas)
        let pair = first == second ? [a] : [a, b]
        book.add(
            "Observed share · " + title,
            "\(study.eye) · \(study.bins) equal intervals per recording · gray dash indicates a gap",
            ["Session", "Day", "Duration (s)", "Observed (s)", "Missing", "Off screen"],
            pair.map {
                [
                    $0.session, $0.day, number($0.duration), number($0.distribution.total), String($0.missing),
                    String($0.offscreen),
                ]
            },
            figure: AnyView(IntervalChart(results: pair, area: area)))
        book.layout(study.areas, detail: "\(study.display[0]) × \(study.display[1]) · \(study.eye)")
        book.sessions(study, area: area, title: title)
        return book
    }

    private mutating func sessions(_ study: AreaStudy, area: Int, title: String) {
        for session in study.sessions {
            let context = "\(session.session) · \(session.day) · \(session.scenario) · \(study.eye)"
            summary(session.distribution, areas: study.areas, detail: context)
            let width = session.duration / Double(study.bins)
            add(
                "Time course · " + title, context,
                ["Interval", "Start (s)", "End (s)", "Observed (s)", "Dwell (s)", "Share (%)"],
                session.intervals.enumerated().map { i, bin in
                    [
                        String(i + 1), Self.number(Double(i) * width), Self.number(Double(i + 1) * width),
                        Self.number(bin.observed),
                        Self.number(bin.observed > 0 ? bin.seconds[area] : nil),
                        Self.number(bin.share(area).map { $0 * 100 }),
                    ]
                })
        }
    }
}

private struct IntervalChart: View {
    let results: [AreaStudy.Result]
    let area: Int
    var body: some View {
        VStack(spacing: 14) {
            ForEach(results.indices, id: \.self) { i in
                let result = results[i]
                Text("\(i == 0 ? "A" : "B") · \(result.day) · \(result.scenario) · 0 to 100%").font(.headline)
                HStack(spacing: 4) {
                    ForEach(result.intervals.indices, id: \.self) { j in
                        let share = result.intervals[j].share(area)
                        ZStack(alignment: .bottom) {
                            Rectangle().fill(Color.gray.opacity(0.13))
                            if let share {
                                Rectangle().fill(i == 0 ? Color.teal : .indigo).frame(height: 100 * share)
                            } else {
                                Text("—").frame(height: 100)
                            }
                        }.frame(height: 100)
                    }
                }
            }
        }
    }
}

private struct MapFigure: View {
    let plot: GazePlot
    let areas: [GazeArea]
    var body: some View {
        plot.overlay {
            Canvas { context, size in
                for (i, area) in areas.enumerated() {
                    let box = area.bounds.applying(CGAffineTransform(scaleX: size.width, y: size.height))
                    let path = area.shape == .ellipse ? Path(ellipseIn: box) : Path(box)
                    context.stroke(path, with: .color(.white), lineWidth: 2)
                    context.draw(
                        Text("\(i + 1)").bold().foregroundColor(.white),
                        at: CGPoint(x: min(size.width - 12, box.minX + 12), y: min(size.height - 12, box.minY + 12)))
                }
            }
        }.aspectRatio(plot.aspect, contentMode: .fit)
    }
}
