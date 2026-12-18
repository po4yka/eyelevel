import SwiftUI

struct PlayerEventBar: View {
    enum Kind: String, CaseIterable {
        case targets = "Steps"
        case rejected = "Rejected steps"
        case gaps = "Gaps"
        case blinks = "Blinks"
        case issues = "Quality issues"
        case loss = "Tracking loss"
        case unpaired = "Missing pairs"
        case marks = "Bookmarks"
        case fixations = "Fixations"
        case saccades = "Saccades"
    }

    let model: PlayerModel
    let timeline: PlayerTimeline
    let pair: DetectorPair
    @State private var kind = Kind.targets
    @State private var preview: Int?
    @State private var time = ""
    @State private var showEvents = false

    private var events: [Int] {
        switch kind {
        case .targets, .rejected:
            timeline.targets.compactMap { item in
                kind == .targets || !item.visit.outcome.accepted ? item.range.first : nil
            }
        case .gaps: timeline.gapIndices
        case .blinks: model.track?.events.map(\.onset) ?? timeline.blinks
        case .issues: model.quality?.issues ?? []
        case .loss: model.quality?.losses ?? []
        case .unpaired: model.comparisonScan?.losses(pair) ?? []
        case .marks: model.marks
        case .fixations: model.gaze?.fixationFrames ?? []
        case .saccades: model.gaze?.saccadeFrames ?? []
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            tools
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    bands
                    Rectangle().fill(Color.primary).frame(width: 2)
                        .offset(x: fraction(preview ?? model.index) * (geometry.size.width - 2))
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { drag in
                        if preview == nil { model.stop() }
                        let progress = min(1, max(0, drag.location.x / max(1, geometry.size.width)))
                        preview =
                            duration > 0
                            ? timeline.nearest(to: progress * duration) : Int((progress * Double(last)).rounded())
                    }.onEnded { _ in
                        if let preview { model.seek(preview) }
                        preview = nil
                    })
            }.frame(height: 32)
                .accessibilityElement().accessibilityLabel("Presentation timeline")
                .accessibilityValue("Frame \(model.index) of \(last)")
                .accessibilityAdjustableAction { direction in
                    model.seek(model.index + (direction == .increment ? 1 : -1))
                }
            legend
        }.onAppear { if timeline.targets.isEmpty { kind = .marks } }
            .onChange(of: model.gaze?.session) { kind = model.gaze == nil ? .marks : .fixations }
    }

    private var tools: some View {
        let list = events
        let before = list.last { $0 < model.index }
        let after = list.first { $0 > model.index }
        return HStack {
            Picker("Events", selection: $kind) {
                ForEach(Kind.allCases, id: \.self) { Text(LocalizedStringKey($0.rawValue)).tag($0) }
            }.labelsHidden().fixedSize()
            Button(String(list.count), systemImage: "list.bullet") { showEvents = true }
                .disabled(list.isEmpty).help("Browse events")
                .popover(isPresented: $showEvents) { eventList(list) }
            Button("Previous event", systemImage: "chevron.left") { if let before { model.seek(before) } }
                .disabled(before == nil).labelStyle(.iconOnly).keyboardShortcut(.leftArrow, modifiers: .option)
            Button("Next event", systemImage: "chevron.right") { if let after { model.seek(after) } }
                .disabled(after == nil).labelStyle(.iconOnly).keyboardShortcut(.rightArrow, modifiers: .option)
            if (kind == .issues || kind == .loss) && model.quality == nil {
                Button("Scan quality", action: model.scanQuality)
            }
            Spacer()
            Button(model.marks.contains(model.index) ? "Unmark" : "Bookmark", systemImage: "bookmark") {
                model.mark()
                kind = .marks
            }.keyboardShortcut("m", modifiers: [])
            TextField("Seconds", text: $time).frame(width: 74)
                .onSubmit {
                    if let seconds = Double(time), seconds.isFinite { model.seek(timeline.nearest(to: seconds)) }
                    time = ""
                }
        }
    }

    private func eventList(_ list: [Int]) -> some View {
        VStack(alignment: .leading) {
            Text(LocalizedStringKey(kind.rawValue)).font(.headline).padding(.horizontal)
            List(list, id: \.self) { index in
                Button {
                    showEvents = false
                    model.seek(index)
                } label: {
                    HStack {
                        Text("#\(index)").bold()
                        Text(eventDescription(index)).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.3f s", timeline.elapsed(index))).foregroundStyle(.secondary)
                    }.monospacedDigit().contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(.vertical).frame(width: 360, height: 270)
    }

    private func eventDescription(_ index: Int) -> String {
        if kind == .unpaired, let sample = model.comparisonScan?.sample(at: index) {
            let sides = [
                sample.right.distance(pair) == nil ? "Right" : nil, sample.left.distance(pair) == nil ? "Left" : nil,
            ]
            return pair.rawValue + " · " + sides.compactMap { $0 }.joined(separator: " + ")
        }
        if kind == .issues || kind == .loss, let scan = model.quality {
            let sample = scan.samples[index]
            return ([sample.verdict.rawValue] + sample.issues.map(\.rawValue)).joined(separator: " · ")
        }
        if let item = timeline.visit(at: index) {
            return "Step \(item.visit.sourceIndex + 1) · \(item.visit.outcome.label)"
        }
        return ""
    }

    private var duration: Double { timeline.elapsed(last) }
    private var last: Int { timeline.times.count - 1 }
    private func fraction(_ i: Int) -> Double {
        duration > 0 ? timeline.elapsed(i) / duration : Double(i) / Double(max(1, last))
    }

    private var bands: some View {
        Canvas { context, size in
            func band(_ start: Int, _ end: Int, _ y: CGFloat, _ height: CGFloat, _ color: Color) {
                let left = fraction(start) * size.width
                let right = end > last ? size.width : fraction(end) * size.width
                let rect = CGRect(x: min(left, size.width - 2), y: y, width: max(2, right - left), height: height)
                context.fill(Path(rect), with: .color(color))
            }
            for tick in 1..<20 {
                let rect = CGRect(
                    x: size.width * CGFloat(tick) / 20, y: 18, width: 1, height: tick.isMultiple(of: 5) ? 14 : 6)
                context.fill(Path(rect), with: .color(.secondary.opacity(0.4)))
            }
            if model.loop { band(model.lower, model.upper + 1, 0, 32, .blue.opacity(0.22)) }
            for item in timeline.targets where !item.range.isEmpty {
                band(
                    item.range.lowerBound, item.range.upperBound, 3, 10,
                    item.visit.outcome.accepted ? .secondary.opacity(0.6) : .red)
                if !item.eligible.isEmpty && timeline.captureUsable {
                    band(item.eligible.lowerBound, item.eligible.upperBound, 3, 10, .teal)
                }
            }
            if let gaze = model.gaze { drawGaze(gaze, band: band) }
            if let scan = model.quality { drawQuality(scan, band: band) }
            for i in timeline.gapIndices { band(i, i, 0, 32, .orange) }
            for i in model.track?.events.map(\.onset) ?? timeline.blinks { band(i, i, 20, 4, .purple) }
            for i in model.marks { band(i, i, 0, 12, .blue) }
        }.background(.quaternary, in: RoundedRectangle(cornerRadius: 5)).clipped()
    }

    private func drawGaze(_ gaze: PlayerGaze, band: (Int, Int, CGFloat, CGFloat, Color) -> Void) {
        for span in gaze.spans {
            band(
                span.frames.lowerBound, span.frames.upperBound + 1, 14, 5, span.event.kind == .fixation ? .mint : .pink)
        }
    }

    private func drawQuality(_ scan: ReviewScan, band: (Int, Int, CGFloat, CGFloat, Color) -> Void) {
        for (offset, start) in scan.transitions.enumerated() {
            let end = offset + 1 < scan.transitions.count ? scan.transitions[offset + 1] : last + 1
            let verdict = scan.samples[start].verdict
            band(start, end, 25, 6, verdict == .reliable ? .teal : verdict == .review ? .orange : .red)
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            if !timeline.targets.isEmpty {
                Text("Usable interval").foregroundStyle(.teal)
                Text("Rejected").foregroundStyle(.red)
            }
            if model.gaze != nil {
                Text("Fixation").foregroundStyle(.mint)
                Text("Saccade").foregroundStyle(.pink)
            }
            Text("Gap").foregroundStyle(.orange)
            Text(model.track == nil ? "Label blink" : "Detected blink").foregroundStyle(.purple)
            Text("Bookmark").foregroundStyle(.blue)
            if model.quality != nil { Text("Lower strip · quality") }
            Spacer()
            if let preview {
                Text("Frame \(preview) · \(String(format: "%.3f s", timeline.elapsed(preview)))")
            } else {
                Text("Click or drag to seek")
            }
        }.font(.caption).monospacedDigit()
    }
}
