import SwiftUI

extension LightingSample.Cue {
    var advice: String {
        switch self {
        case .dark: "Low brightness. Add light in front."
        case .bright: "High brightness. Soften the light."
        case .glare: "Eye highlights. Check for reflections on glasses."
        case .backlight: "Bright background. Check for backlight."
        case .leftLight: "Left side of the image is brighter. Check side lighting."
        case .rightLight: "Right side of the image is brighter. Check side lighting."
        case .overhead: "Upper face is brighter. Check shadows under the brow."
        case .below: "Lower face is brighter. Check light from below."
        case .uneven: "Uneven eye lighting. Check for shadows."
        case .unstable: "Brightness fluctuates. Check the lamp and auto exposure."
        }
    }
}

struct LightingView: View {
    let data: LightingReport
    let preview: Bool

    init(sample: LightingSample) {
        var snapshot = LightingReport()
        snapshot.add(sample, stream: "")
        data = snapshot
        preview = true
    }

    init(report: LightingReport) {
        data = report
        preview = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Measured lighting", systemImage: "sun.max").font(.headline)
            if !preview {
                Text(
                    AppText.format(
                        "Sample means · Scene %lld of %lld checks · Face %lld · Both eyes %lld",
                        data[.scene]?.count ?? 0, data.attempts, data[.face]?.count ?? 0,
                        data[.eyeDifference]?.count ?? 0))
            }
            Text(
                AppText.format(
                    "Brightness (0–255) · Scene %@ · Face %@ · Background %@",
                    value(.scene), value(.face), value(.background))
            ).monospacedDigit()
            cues
            DisclosureGroup("Lighting details") {
                LightingDetails(data: data, preview: preview)
            }
        }.font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private func value(_ metric: LightingSample.Metric) -> String {
        data[metric].map { String(format: "%.0f", $0.mean) } ?? "—"
    }

    private var cues: some View {
        ForEach(LightingSample.Cue.allCases, id: \.self) { cue in
            let count = data.count(cue)
            if count > 0 {
                Text(AppText.text(cue.advice) + (preview ? "" : " ×\(count)"))
                    .foregroundStyle(.primary)
            }
        }
    }
}

struct LightingDetails: View {
    let data: LightingReport
    let preview: Bool

    private func value(_ metric: LightingSample.Metric) -> String {
        guard let stats = data[metric] else { return "—" }
        let percent = metric.range.upperBound == 1
        return String(format: percent ? "%.1f%%" : "%.1f", stats.mean * (percent ? 100 : 1))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(
                AppText.format(
                    "Scene · Contrast %@ · Shadows %@ · Highlights %@ · Red − blue %@",
                    value(.contrast), value(.shadows), value(.highlights), value(.redMinusBlue)))
            Text(
                AppText.format(
                    "Face · Contrast %@ · Shadows %@ · Highlights %@",
                    value(.faceContrast), value(.faceShadows), value(.faceHighlights)))
            Text(
                AppText.format(
                    "Source image · Right − left %@ · Bottom − top %@",
                    value(.horizontal), value(.vertical)))
            Text(
                AppText.format(
                    "Eye brightness difference %@ · Recent scene range %@",
                    value(.eyeDifference), value(.variation)))
            eye(true)
            eye(false)
            if !preview, let scene = data[.scene] {
                Text(
                    AppText.format(
                        "Scene range %.0f–%.0f · Background samples %lld · Variation windows %lld",
                        scene.low, scene.high, data[.background]?.count ?? 0, data[.variation]?.count ?? 0))
            }
            Text("Image estimates only. Dashes indicate missing measurements. Check against your planned lighting.")
                .foregroundStyle(.secondary)
        }.monospacedDigit().font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func eye(_ left: Bool) -> some View {
        let label = AppText.text(left ? "Left eye" : "Right eye")
        let key: LightingSample.Metric = left ? .left : .right
        return Text(
            AppText.format(
                "%@ (%lld) · Brightness %@ · Contrast %@ · Detail %@ · Shadows %@ · Highlights %@",
                label, data[key]?.count ?? 0, value(key), value(left ? .leftContrast : .rightContrast),
                value(left ? .leftDetail : .rightDetail), value(left ? .leftDark : .rightDark),
                value(left ? .leftBright : .rightBright)))
    }
}

struct LightingReview: View {
    let report: RecordingReport
    let stream: URL
    @State private var result: LightingReport?

    var body: some View {
        Group {
            if let result {
                LightingView(report: result)
            } else {
                Text("Lighting summary unavailable.").foregroundStyle(.secondary)
            }
        }.task(id: stream) {
            result = nil
            let session = stream.deletingLastPathComponent()
            let folder = report.stream.contains("/") ? session.deletingLastPathComponent() : session
            let loaded = await Task.detached { try? LightingReport.read(for: report, in: folder) }.value
            if !Task.isCancelled { result = loaded }
        }
    }
}
