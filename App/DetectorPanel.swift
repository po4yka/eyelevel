import SwiftUI

struct DetectorMarks: View {
    let sample: DetectorSample
    let source: CGImage
    let pair: DetectorPair
    var layer: Layer = .both
    var region: CGRect?

    enum Layer { case first, second, both }

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(x: 0, y: 0, width: source.width, height: source.height)
            let box = region ?? bounds
            let scale = min(size.width / box.width, size.height / box.height)
            guard scale > 0 else { return }
            context.translateBy(x: size.width / 2, y: size.height / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.midX, y: -box.midY)
            if region != nil { context.draw(Image(decorative: source, scale: 1), in: bounds) }
            for eye in [sample.right, sample.left] {
                draw(eye, context: context, unit: 1 / scale)
            }
        }.allowsHitTesting(false)
    }

    private func draw(_ eye: DetectorEye, context: GraphicsContext, unit: CGFloat) {
        let (a, b) = eye.positions(pair)
        if layer == .both, let a, let b {
            var line = Path()
            line.addLines([a, b])
            context.stroke(line, with: .color(.white), lineWidth: unit)
        }
        if layer != .second, let a {
            var cross = Path()
            cross.move(to: CGPoint(x: a.x - 5 * unit, y: a.y))
            cross.addLine(to: CGPoint(x: a.x + 5 * unit, y: a.y))
            cross.move(to: CGPoint(x: a.x, y: a.y - 5 * unit))
            cross.addLine(to: CGPoint(x: a.x, y: a.y + 5 * unit))
            context.stroke(cross, with: .color(.black), lineWidth: 3 * unit)
            context.stroke(cross, with: .color(.yellow), lineWidth: 2 * unit)
        }
        if layer != .first, let b {
            let circle = Path(
                ellipseIn: CGRect(x: b.x - 7 * unit, y: b.y - 7 * unit, width: 14 * unit, height: 14 * unit))
            context.stroke(circle, with: .color(.black), lineWidth: 3 * unit)
            context.stroke(circle, with: .color(.mint), lineWidth: 2 * unit)
        }
    }
}

struct DetectorPanel: View {
    let model: PlayerModel
    let pair: DetectorPair

    var body: some View {
        if let frame = model.frame, let sample = frame.comparison {
            Text(model.comparisonScan?.range.contains(frame.index) == true ? "From scan" : "Current frame")
                .font(.headline)
            if sample.faces != 1 && sample.right.tracked == nil && sample.left.tracked == nil {
                Label(
                    sample.faces == 0 ? "No face detected" : "Multiple faces detected",
                    systemImage: "person.crop.rectangle")
                Text("Both eyes need one visible face. Step to another frame or scan the range to find missing pairs.")
                    .foregroundStyle(.secondary)
            } else {
                Text("Faces \(sample.faces) · \(status(sample))")
                eye("Right", sample.right, frame, sample)
                eye("Left", sample.left, frame, sample)
            }
            Text(
                String(
                    format: "Vision %.1f ms · Iris +%.1f ms\nTracking %.1f ms", sample.visionMS, sample.irisMS,
                    sample.trackMS)
            )
            .foregroundStyle(.secondary)
        }
        if let scan = model.comparisonScan {
            Divider()
            Text("Scan · \(scan.range.lowerBound)–\(scan.range.upperBound) · \(scan.range.count) frames").font(
                .headline)
            let rows = scan.results(pair)
            ForEach(rows.indices, id: \.self) { i in
                stats(i == 0 ? "Right" : "Left", rows[i])
            }
        }
        Text(
            "Distances show agreement in source pixels. The detectors share Vision landmarks. Accuracy needs independent labels."
        )
        .foregroundStyle(.secondary)
        Divider()
    }

    private func status(_ sample: DetectorSample) -> String {
        if pair == .iris { return sample.blink?.rawValue ?? "Unavailable" }
        if let reason = sample.reason { return "\(sample.phase.rawValue) · \(reason.rawValue)" }
        return sample.phase.rawValue
    }

    private func eye(_ name: String, _ eye: DetectorEye, _ frame: PlayerFrame, _ sample: DetectorSample) -> some View {
        let (a, b) = eye.positions(pair)
        let seed = pair == .anchors && sample.initialized
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(name, value: seed ? "Vision seed" : pixels(eye.distance(pair))).bold()
            HStack {
                if let region = eye.region {
                    DetectorMarks(sample: sample, source: frame.source, pair: pair, region: region)
                        .frame(width: 96, height: 64).clipShape(.rect(cornerRadius: 5))
                }
                VStack(alignment: .leading) {
                    Text("+  " + point(a))
                    Text("○  " + point(b))
                    if pair == .iris && eye.state != .missing {
                        Text(eye.state.rawValue + (eye.quality.map { String(format: " · Q %.2f", $0) } ?? ""))
                            .foregroundStyle(.secondary)
                    }
                }.font(.caption)
            }
        }
    }

    private func stats(_ name: String, _ row: DetectorStats) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(name) · \(row.paired) pairs").bold()
            Text("\(pair.first) \(row.first) · \(pair.second) \(row.second)")
            if row.seeds > 0 { Text("Excluded seeds · \(row.seeds)") }
            Text("Median \(pixels(row.median)) · P95 \(pixels(row.p95))")
            if let ref = row.reference {
                Text("Stored iris labels · \(ref.labelCount)").bold()
                Text("Pupil · \(ref.pupilCount) matched · median \(pixels(ref.pupilMedian))")
                Text("Iris · \(ref.irisCount) matched · median \(pixels(ref.irisMedian))")
            }
            HStack {
                if let worst = row.worst { Button("Max · #\(worst)") { model.seek(worst) } }
                if let missing = row.missing { Button("Missing · #\(missing)") { model.seek(missing) } }
            }.controlSize(.small).disabled(model.scanProgress != nil)
        }
    }

    private func pixels(_ value: Double?) -> String {
        value.map { String(format: "%.2f px", $0) } ?? "—"
    }

    private func point(_ p: CGPoint?) -> String {
        guard let p else { return "Missing" }
        return String(format: "%.1f, %.1f", p.x, p.y)
    }
}
