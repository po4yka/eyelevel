import Foundation

struct AccuracyLight: Decodable, Sendable {
    struct Reading: Decodable {
        let count: Int
        let mean: Double
        var valid: Bool { count >= 1 && count <= Int(Int32.max) && (0...255).contains(mean) }
    }
    let scene: Reading
    let face: Reading?
    var valid: Bool { scene.valid && face?.valid != false && (face?.count ?? 0) <= scene.count }
}

extension AccuracyReport {
    func validateConditions(_ items: [Session]) throws {
        guard let comparisonKey else { return }
        if let screenArrangement, screenArrangement.count != 64 || !screenArrangement.allSatisfy(\.isHexDigit) {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard comparisonKey.count == 64, comparisonKey.allSatisfy(\.isHexDigit),
            let camera, !camera.isEmpty, let fit, fit.split == (instrument ? "evaluator" : "train"),
            let scenario = fit.scenario, !scenario.isEmpty, (fit.distanceMm ?? 1) > 0,
            method == (fixedBaseline == nil ? "fixed_head_affine_iris_uv" : "head_geometry_iris_uv")
        else { throw CocoaError(.fileReadCorruptFile) }
        if let distance = fit.distanceMm, let geometryMm, distance != geometryMm[2] {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard Set(items.map { $0.session.lowercased() }).count == items.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for item in items {
            guard item.session.lowercased() != fit.session.lowercased(), item.split == "evaluator",
                !item.scenario.isEmpty, item.placement == fit.placement,
                item.position == fit.position, item.placement?.valid(for: item.position) != false,
                item.distanceMm == fit.distanceMm, item.measuredLight?.valid != false,
                [item.position, item.lighting, fit.lighting].compactMap({ $0 }).allSatisfy({
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 128
                })
            else { throw CocoaError(.fileReadCorruptFile) }
        }
    }
}

/// Keep only original scores. A comparison does not need traces, videos or fixation events.
struct AccuracyConditions {
    struct Key: Hashable {
        let position, placement, lighting, arrangement: String?
        let distance: Double?
        let unknown: String?
        var session: String?
    }

    struct Entry {
        let key: Key
        let session, day, scenario, fit, fitDay: String
        let fitLighting: String?
        let light: AccuracyLight?
        let targets: [AccuracyRecommendation.Target: Int]
        let overall: AccuracyReport.Group
        let poses: [String: AccuracyReport.Group]
        let placement: CameraPlacement?

        init(_ item: AccuracyReport.Session, fit: AccuracyReport.Fit, arrangement: String?) {
            session = item.session
            day = item.day
            scenario = item.scenario
            self.fit = fit.session
            fitDay = fit.day
            fitLighting = fit.lighting
            light = item.measuredLight
            targets = item.fixations.reduce(into: [:]) { counts, fix in
                counts[.init(pose: fix.pose, point: fix.target), default: 0] += 1
            }
            overall = item.overall
            poses = item.poses
            placement = item.placement
            key = Key(
                position: item.position, placement: item.placement?.argument, lighting: item.lighting,
                arrangement: arrangement,
                distance: item.distanceMm, unknown: item.position == nil || item.lighting == nil ? item.session : nil)
        }
    }

    struct Selection {
        enum Axis: String, CaseIterable {
            case both = "All conditions"
            case angle = "Camera angle"
            case light = "Lighting"
        }
        var scenario: String
        var pose: String?
        var axis = Axis.both
        var eye = AccuracyReport.Eye.binocular
        var metric = AccuracyReport.Metric.screen
        var p95 = false
        var separateSessions = false
        var reference: Key?

        func includes(_ key: Key, relativeTo base: Key) -> Bool {
            if key == base || axis == .both { return true }
            guard key.unknown == nil, base.unknown == nil, key.distance == base.distance else { return false }
            switch axis {
            case .both: return true
            case .angle: return key.lighting == base.lighting
            case .light:
                return key.position == base.position && key.placement == base.placement
                    && key.arrangement == base.arrangement
            }
        }
    }

    struct Row: Identifiable {
        let entries: [Entry]
        let id: Key
        let frames, eligible, measured, days: Int
        let value, coverage: Double?
        let scene, face: Double?

        init(_ key: Key, entries: [Entry], selection: Selection) {
            id = key
            self.entries = entries
            days = Set(entries.map(\.day)).count
            let groups = entries.compactMap { entry in
                if let pose = selection.pose { return entry.poses[pose] }
                return entry.overall
            }
            frames = groups.reduce(0) { $0 + $1.score(selection.eye).frames }
            eligible = groups.reduce(0) { $0 + $1.eligibleFrames }
            coverage = eligible > 0 ? 100 * Double(frames) / Double(eligible) : nil
            let values = groups.compactMap { $0.value(selection.eye, selection.metric, p95: selection.p95) }
            measured = values.count
            value = selection.metric == .coverage ? coverage : Self.mean(values)
            scene = Self.mean(entries.compactMap { $0.light?.scene.mean })
            face = Self.mean(entries.compactMap { $0.light?.face?.mean })
        }

        private static func mean(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            return values.reduce(0) { $0 + $1 / Double(values.count) }
        }

        func delta(from reference: Row) -> Double? {
            guard let value, let base = reference.value else { return nil }
            return value - base
        }
    }

    let key, camera, method: String
    let geometry: [Double]?
    let display: [Int]
    let trainingScenario: String
    private(set) var entries: [Entry]
    var scenarios: [String] { Set(entries.map(\.scenario)).sorted() }

    init(_ report: AccuracyReport) throws {
        try report.validate()
        guard !report.instrument, let key = report.comparisonKey, let camera = report.camera,
            let display = report.displayPixels, let fit = report.fit, let method = report.method,
            let scenario = fit.scenario, let sessions = report.sessions
        else { throw LocalFailure("Create a new personal evaluation with recording conditions.") }
        self.key = key
        self.camera = camera
        self.display = display
        self.method = method
        trainingScenario = scenario
        geometry = report.geometryMm
        entries = sessions.map { Entry($0, fit: fit, arrangement: report.screenArrangement) }
    }

    mutating func append(_ other: Self) throws {
        guard key == other.key, camera == other.camera, method == other.method,
            trainingScenario == other.trainingScenario, display == other.display, geometry == other.geometry
        else { throw LocalFailure("Camera, display, geometry, fit method or timing differs.") }
        let all = entries + other.entries
        guard Set(all.map { $0.session.lowercased() }).count == all.count,
            Set(all.map(\.day)).isDisjoint(with: all.map(\.fitDay)),
            Set(all.map { $0.session.lowercased() }).isDisjoint(with: all.map { $0.fit.lowercased() })
        else { throw LocalFailure("Duplicate session or overlap between training and evaluation.") }
        entries = all
    }

    func rows(_ selection: Selection) -> [Row] {
        let chosen = entries.filter { $0.scenario == selection.scenario }
        if selection.separateSessions {
            return chosen.map { item in
                var key = item.key
                key.session = item.session
                return Row(key, entries: [item], selection: selection)
            }
        }
        let grouped = Dictionary(grouping: chosen, by: \.key)
        var seen = Set<Key>()
        return chosen.compactMap { item in
            guard seen.insert(item.key).inserted, let list = grouped[item.key] else { return nil }
            return Row(item.key, entries: list, selection: selection)
        }
    }
}
