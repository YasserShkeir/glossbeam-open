import AppKit
import ApplicationServices
import Darwin
import ServiceManagement
import SwiftUI

enum MacLayout {
    static var direction: SwiftUI.LayoutDirection {
        let language = Bundle.main.preferredLocalizations.first ?? "en"
        return Locale.Language(identifier: language).characterDirection == .rightToLeft ? .rightToLeft : .leftToRight
    }
}

extension View {
    /// Windows and accessory panels host separate SwiftUI trees.
    /// Give each root the direction of the app's selected localization.
    func glossMacLayoutDirection() -> some View {
        environment(\.layoutDirection, MacLayout.direction)
    }
}

// The pairing code and the address shown to an iPhone or iPad. The open edition links none.

/// How text reaches Glossbeam. The download reads the selection in other apps
/// through Accessibility. The Mac App Store edition runs in the App Sandbox,
/// where that is not available to any app, so it is handed the text instead:
/// by the Services menu, or by a copy.
enum CaptureRoute {
    static let readsSelections = true
}

enum Accessibility {
    static var isGranted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that sends the user to Privacy & Security.
    static func request() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// The "Grant access" button: the system's own request the first time (it also puts Glossbeam
    /// in the list), then straight to the list. One window at a time, never both.
    static func ask() {
        let asked = "accessibilityAsked"
        if UserDefaults.standard.bool(forKey: asked) {
            openSettings()
        } else {
            UserDefaults.standard.set(true, forKey: asked)
            request()
        }
    }
}

enum LaunchAtLogin {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

enum AppNames {
    /// Names for the apps on the default "never read in" list, for Macs
    /// where they are not installed and the system cannot supply one.
    private static let known = [
        "com.1password.1password": "1Password",
        "com.agilebits.onepassword7": "1Password 7",
        "com.apple.keychainaccess": "Keychain Access",
        "com.apple.Passwords": "Passwords",
        "com.bitwarden.desktop": "Bitwarden",
        "com.lastpass.LastPass": "LastPass",
    ]

    static func name(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return known[bundleID] ?? bundleID
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}
