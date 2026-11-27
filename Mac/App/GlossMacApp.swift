import SwiftUI

@main
struct GlossbeamMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ObservedObject private var model = AppModel.shared

    /// SwiftUI writes this back while it lays the menu bar out, often with
    /// the value it already has. Passing every write to the model would
    /// publish a change inside a view update and start a loop, so only a
    /// real change goes through, and after the update has finished.
    private var menuBarIconShown: Binding<Bool> {
        return Binding(get: { model.showMenuBarIcon }, set: { shown in
            guard shown != model.showMenuBarIcon else { return }
            DispatchQueue.main.async {
                if model.showMenuBarIcon != shown { model.showMenuBarIcon = shown }
            }
        })
    }

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarIconShown) {
            MenuView().glossMacLayoutDirection()
        } label: {
            Image(systemName: model.capturing ? "highlighter" : "pencil.slash")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let theme = UserDefaults.standard.string(forKey: "debugAppearance") {
            NSApp.appearance = NSAppearance(named: theme == "dark" ? .darkAqua : .aqua)
        }
        #endif
        AppModel.shared.start()
        // SwiftUI puts its own handler for "the app was opened again" in place
        // after launch and does not pass the request on, so ours goes in last.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            NSAppleEventManager.shared().setEventHandler(
                self, andSelector: #selector(self.handleReopen(_:withReply:)),
                forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEReopenApplication))
        }
        // With the menu bar icon hidden there is nothing to click, so a launch
        // by hand opens Settings. A launch at login stays out of the way.
        if !AppModel.shared.showMenuBarIcon, !Self.launchedAtLogin {
            SettingsWindowController.shared.show(tab: .general)
        }
    }

    /// Opening Glossbeam while it is already running (Spotlight, Finder,
    /// Launchpad) is the way back in when its menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        reopened()
        return false
    }

    /// The same request as it arrives from the system. SwiftUI does not always
    /// pass it on to `applicationShouldHandleReopen`, so it is taken here too.
    @objc func handleReopen(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        reopened()
    }

    private var lastReopen = Date.distantPast

    private func reopened() {
        // Both routes can deliver one request; act on it once.
        guard Date().timeIntervalSince(lastReopen) > 0.5 else { return }
        lastReopen = Date()
        glossLog.info("opened again while running: showing Settings")
        SettingsWindowController.shared.show(tab: AppModel.shared.showMenuBarIcon ? nil : .general)
    }

    /// True when the system started the app as a login item, or when it came
    /// up within two minutes of the Dock, which starts when the user logs in.
    private static var launchedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.eventID == kAEOpenApplication,
           event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem {
            return true
        }
        if let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.launchDate {
            return Date().timeIntervalSince(dock) < 120
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppModel.shared.store.saveNow()
    }

}
