import AppKit
import KryCommanderCore

/// UI string lookup (en + cs in Resources/*.lproj, copied into the app bundle by build.sh).
func L(_ key: String, _ args: CVarArg...) -> String {
    let f = NSLocalizedString(key, bundle: .main, value: key, comment: "")
    return args.isEmpty ? f : String(format: f, arguments: args)
}

/// Set once at launch; receives the localization key of every Core error shown to the user (usage log).
nonisolated(unsafe) var errorReporter: (@Sendable (String) -> Void)?

/// Localized message for a Core error.
func message(for error: CoreError) -> String {
    errorReporter?(error.localizationKey)
    return L(error.localizationKey, error.subject ?? "")
}

/// Language the UI strings resolve to ("en" or "cs"); sizes and dates follow it.
let uiLocale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
func formatBytes(_ n: Int64) -> String { Display.size(n, locale: uiLocale) }
func formatDate(_ d: Date) -> String { Display.date(d, locale: uiLocale) }

/// UI language override. macOS reads the app's `AppleLanguages` default at launch, so a change applies after a relaunch;
/// "" removes the override and the app follows the system language again.
@MainActor enum AppLanguage {
    static let atLaunch = current
    static var current: String { (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String])?.first ?? "" }
    static func set(_ code: String) {
        if code.isEmpty { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        else { UserDefaults.standard.set([code], forKey: "AppleLanguages") }
    }
    static func relaunch() {
        let cfg = NSWorkspace.OpenConfiguration(); cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
