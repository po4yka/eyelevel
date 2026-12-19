import SwiftUI

struct AccuracyAdvice: View {
    let advice: AccuracyRecommendation
    let prepare: (AccuracyRecommendation.Candidate) -> Void

    @ViewBuilder private func details(_ best: AccuracyRecommendation.Candidate) -> some View {
        Text(best.row.label).bold()
        if let change = advice.adjustment { Text(change) }
        Text(advice.evidence).monospacedDigit()
        Text(advice.advantage)
        Text(AppText.format("Evaluation days %lld · Sessions %lld", best.days.count, best.row.entries.count))
        if let face = best.row.face {
            Text(AppText.format("Aim for similar face brightness · %.0f/255", face))
        }
        if advice.provisional {
            Text("Check the setups on another day before relying on this result.")
        }
        if let entry = best.row.entries.first, let name = RecordingScenario.Name(rawValue: entry.scenario),
            name.splits.contains("evaluator")
        {
            Button("Prepare another evaluation…") { prepare(best) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(advice.title, systemImage: advice.best == nil ? "info.circle" : "scope").font(.headline)
            if let best = advice.best {
                details(best)
            }
            Text(
                "Uses both eyes and all sessions per setup. Lower worst session P95 wins. Every session needs at least 95% coverage."
            )
            .font(.callout).foregroundStyle(.secondary)
            if !advice.excluded.isEmpty {
                DisclosureGroup(AppText.format("Excluded setups · %lld", advice.excluded.count)) {
                    ForEach(advice.excluded.indices, id: \.self) { index in
                        let item = advice.excluded[index]
                        Text(item.label + " · " + AppText.text(item.reason.rawValue))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

extension ReportBook {
    mutating func addRecommendation(_ advice: AccuracyRecommendation) {
        if let best = advice.best {
            add(
                advice.title, best.row.label,
                ["Paired errors", "Max median", "Max P95", "Min cover %", "Days", "Sessions", "Face (0–255)"],
                advice.ranked.map { item in
                    [
                        item.row.label, advice.metric.format(item.median), advice.metric.format(item.p95),
                        Self.number(item.coverage), String(item.days.count), String(item.row.entries.count),
                        Self.number(item.row.face),
                    ]
                })
            if let change = advice.adjustment {
                add(
                    "Setup changes", advice.reference.label, ["Reference", "Change"],
                    change.split(separator: "\n").map { [advice.reference.label, String($0)] })
            }
        } else {
            add("Setup recommendation", advice.title, ["Status"], [[advice.title]])
        }
        if !advice.excluded.isEmpty {
            add(
                "Excluded setups", advice.title, ["Setup", "Reason"],
                advice.excluded.map { [$0.label, AppText.text($0.reason.rawValue)] })
        }
    }
}
