import SwiftUI

enum AppText {
    static let languageKey = "interfaceLanguage"
    static let themeKey = "interfaceAppearance"
    static let childKey = "EYELEVEL_LANGUAGE"

    static var language: String {
        ProcessInfo.processInfo.environment[childKey] ?? UserDefaults.standard.string(forKey: languageKey) ?? "system"
    }

    static func code(_ choice: String, preferred: String? = Bundle.main.preferredLocalizations.first) -> String {
        switch choice {
        case "ru", "en": choice
        default: preferred == "ru" ? "ru" : "en"
        }
    }

    private static let bundles: [String: Bundle] = {
        var tables = [String: Bundle]()
        for name in ["en", "ru"] {
            if let path = Bundle.main.path(forResource: name, ofType: "lproj") {
                tables[name] = Bundle(path: path)
            }
        }
        return tables
    }()

    static func text(_ key: String, language chosen: String? = nil) -> String {
        guard !key.isEmpty, let bundle = bundles[code(chosen ?? language)] else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }

    static func format(_ key: String, _ values: CVarArg...) -> String {
        String(format: text(key), arguments: values)
    }
}

enum InterfaceStyle {
    static let accent = Color(
        nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 0.29, green: 0.84, blue: 0.84, alpha: 1)
            }
            return NSColor(srgbRed: 0, green: 0.39, blue: 0.44, alpha: 1)
        })
    static let badge = Color(red: 0, green: 0.39, blue: 0.44)
    static let highlight = Color(red: 0.24, green: 0.83, blue: 0.84)
    static let banner = LinearGradient(
        colors: [Color(red: 0.05, green: 0.14, blue: 0.24), Color(red: 0.02, green: 0.33, blue: 0.37)],
        startPoint: .leading, endPoint: .trailing)
    static let panel = RoundedRectangle(cornerRadius: 14, style: .continuous)
    static let selection = RoundedRectangle(cornerRadius: 8, style: .continuous)

    static func scheme(_ choice: String) -> ColorScheme? {
        switch choice {
        case "dark": .dark
        case "light": .light
        default: nil
        }
    }
}

private struct WindowStyle: ViewModifier {
    @AppStorage(AppText.languageKey) private var language = "system"
    @AppStorage(AppText.themeKey) private var theme = "system"

    func body(content: Content) -> some View {
        content
            .environment(
                \.locale, language == "system" ? .autoupdatingCurrent : Locale(identifier: AppText.code(language))
            )
            .preferredColorScheme(InterfaceStyle.scheme(theme))
            .tint(InterfaceStyle.accent)
            .monospacedDigit()
    }
}

extension View {
    func eyelevelWindow() -> some View { modifier(WindowStyle()) }

    func workspacePanel() -> some View {
        padding(16).background(.background.secondary, in: InterfaceStyle.panel)
            .overlay { InterfaceStyle.panel.strokeBorder(.quaternary) }
    }
}

struct InterfaceSettings: View {
    @AppStorage(AppText.languageKey) private var language = "system"
    @AppStorage(AppText.themeKey) private var theme = "system"

    var body: some View {
        Section("Appearance and language") {
            Picker("Language", selection: $language) {
                Text("System").tag("system")
                Text(verbatim: "English").tag("en")
                Text(verbatim: "Русский").tag("ru")
            }
            Picker("Appearance", selection: $theme) {
                Text("System").tag("system")
                Text("Light appearance").tag("light")
                Text("Dark appearance").tag("dark")
            }.pickerStyle(.segmented)
        }
    }
}
