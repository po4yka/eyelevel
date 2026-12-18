import Foundation
import SwiftUI
import Testing

struct InterfaceTests {
    private var resources: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("App/Resources")
    }

    private func catalog(_ language: String) throws -> [String: String] {
        let url = resources.appendingPathComponent("\(language).lproj/Localizable.strings")
        let data = try Data(contentsOf: url)
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
    }

    @Test func languageAndAppearance() {
        #expect(AppText.code("system", preferred: "ru") == "ru")
        #expect(AppText.code("ru", preferred: "en") == "ru")
        #expect(AppText.code("en", preferred: "ru") == "en")
        #expect(AppText.code("system", preferred: "de") == "en")
        #expect(InterfaceStyle.scheme("dark") == .dark)
        #expect(InterfaceStyle.scheme("light") == .light)
        #expect(InterfaceStyle.scheme("system") == nil)
        #expect(InterfaceStyle.scheme("invalid") == nil)
    }

    @Test func matchingCatalogs() throws {
        let english = try catalog("en")
        let russian = try catalog("ru")
        #expect(Set(english.keys) == Set(russian.keys))
        for (key, source) in english {
            let translation = try #require(russian[key])
            #expect(source == key)
            #expect(!translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(placeholders(source) == placeholders(translation), "\(key)")
        }
    }

    private func placeholders(_ value: String) -> [String] {
        value.matches(of: /%[.0-9]*[a-zA-Z@%]+/).map { String($0.output) }
    }

    @Test func translatedGuidance() throws {
        let russian = try catalog("ru")
        let bundle = try #require(Bundle(url: resources.appendingPathComponent("ru.lproj")))
        for name in RecordingScenario.Name.allCases {
            let plan = try RecordingScenario.make(
                name: name, seed: 1, split: try #require(name.splits.first), rounds: 1)
            for step in plan.steps {
                #expect(russian[step.pose.instruction] != nil)
                #expect(russian[step.task.instruction] != nil)
            }
        }
        let template = bundle.localizedString(forKey: "Block %lld of %lld", value: nil, table: nil)
        #expect(String(format: template, 2, 3) == "Блок 2 из 3")
        for key in [
            "Overview", "Live Camera", "Record", "Sessions", "Coverage", "Player", "Detectors", "Accuracy", "Settings",
            "Language", "Appearance", "Rehearsal without a camera",
        ] {
            let label = try #require(russian[key])
            #expect(label != key)
        }
        let process = Process()
        _ = try QualityChannel.attach(to: process, split: "test", budget: 60)
        #expect(process.environment?[AppText.childKey] == AppText.code(AppText.language))
    }
}
