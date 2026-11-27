import AppKit

import ApplicationServices

/// Reads the text selected in another app.
///
/// 1. Ask the focused element, and then each of its ancestors, through the
///    Accessibility API. Native apps, Safari and Chrome answer this directly
///    and nothing else is touched. (In a browser the selection belongs to the
///    page's web area, a few levels above whatever has focus.)
/// 2. Failing that, ask the element under the pointer the same way.
/// 3. If the app still says nothing either way and the caller allows it,
///    press the app's own Edit > Copy, read the clipboard, and put back what
///    was there.
///
/// Password fields are never read, by either route.
final class SelectionReader: @unchecked Sendable {
    struct Selection {
        var text: String
        /// Read by pressing the app's Copy, not through accessibility.
        var viaClipboard: Bool
        /// It sits somewhere the user can type (a text box, an editor).
        var editable: Bool
        /// Where it is on screen, measured from the top left of the main
        /// display, when the app can say.
        var bounds: CGRect?
    }

    enum Outcome {
        case text(Selection)
        /// The app answered and nothing is selected.
        case empty
        /// The app gave no answer either way.
        case unknown
        /// Focus is in a password field.
        case secure
    }

    struct Options {
        var allowClipboard: Bool
        /// Where the selecting gesture ended, in screen coordinates measured
        /// from the top left. Used when the app reports no focused element.
        var point: CGPoint?
        /// Used to recognise Chromium browsers, which need waking up.
        var bundleID: String?
        /// Go straight to the clipboard route. Only the test harness sets this.
        var skipAccessibility = false
    }

    private let queue = DispatchQueue(label: "glossbeam.selection-reader", qos: .userInitiated)
    private var copyItems: [pid_t: AXUIElement] = [:]
    private var nudged: Set<pid_t> = []

    /// Clipboard change counts Glossbeam caused itself, so the clipboard watcher
    /// can tell them from a real copy.
    private let guardLock = NSLock()
    private var ownChangeCount = -1

    func isOwnClipboardChange(_ changeCount: Int) -> Bool {
        guardLock.lock()
        defer { guardLock.unlock() }
        return changeCount <= ownChangeCount
    }

    private func markOwnChange(_ changeCount: Int) {
        guardLock.lock()
        ownChangeCount = max(ownChangeCount, changeCount)
        guardLock.unlock()
    }

    func read(pid: pid_t, options: Options, completion: @escaping @MainActor (Outcome) -> Void) {
        queue.async { [self] in
            let outcome = readSync(pid: pid, options: options)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(outcome) }
            }
        }
    }

    // MARK: - Accessibility

    private func readSync(pid: pid_t, options: Options) -> Outcome {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)

        var outcome = options.skipAccessibility ? Outcome.unknown : readThroughAccessibility(app, point: options.point)

        if case .unknown = outcome, !nudged.contains(pid), !options.skipAccessibility {
            // Chromium and Electron keep page text to themselves until an
            // assistive app asks for it. Electron listens for
            // AXManualAccessibility; Chrome and its relatives listen for
            // AXEnhancedUserInterface (and report an error even though it
            // takes effect, about a second later). Asked once per app launch.
            nudged.insert(pid)
            let electron = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
            let chromium = Self.isChromiumBrowser(options.bundleID)
            if chromium {
                AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            }
            if electron || chromium {
                for wait in [300_000, 500_000, 700_000, 900_000] as [useconds_t] {
                    usleep(wait)
                    outcome = readThroughAccessibility(app, point: options.point)
                    if case .unknown = outcome { continue }
                    break
                }
            }
        }

        if case .unknown = outcome, options.allowClipboard {
            if let text = copyThroughClipboard(app: app, pid: pid), !text.isEmpty {
                let focused = element(app, kAXFocusedUIElementAttribute)
                return .text(Selection(text: text, viaClipboard: true, editable: focused.map(isEditable) ?? false, bounds: nil))
            }
        }
        return outcome
    }

    private func readThroughAccessibility(_ app: AXUIElement, point: CGPoint?) -> Outcome {
        var outcome = Outcome.unknown
        if let focused = element(app, kAXFocusedUIElementAttribute) ?? systemFocusedElement() {
            if string(focused, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String) {
                return .secure
            }
            outcome = selection(from: focused, editable: isEditable(focused))
        }
        if case .text = outcome { return outcome }

        if let point {
            var hit: AXUIElement?
            if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success, let hit {
                if string(hit, kAXSubroleAttribute) == (kAXSecureTextFieldSubrole as String) {
                    return .secure
                }
                let underPointer = selection(from: hit, editable: isEditable(hit))
                if case .text = underPointer { return underPointer }
                if case .empty = underPointer { outcome = .empty }
            }
        }
        return outcome
    }

    /// Walks from an element up through its ancestors and returns the first
    /// selected text any of them reports.
    /// True for places the user types into: the element's value can be set.
    private func isEditable(_ target: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(target, kAXValueAttribute as CFString, &settable) == .success else { return false }
        return settable.boolValue
    }

    private func selection(from start: AXUIElement, editable: Bool) -> Outcome {
        var sawEmpty = false
        var current: AXUIElement? = start
        for _ in 0..<10 {
            guard let candidate = current else { break }
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(candidate, kAXSelectedTextAttribute as CFString, &value)
            if status == .success {
                if let text = value as? String, !text.isEmpty {
                    return .text(Selection(text: text, viaClipboard: false, editable: editable, bounds: selectionBounds(candidate)))
                }
                sawEmpty = true
            }
            // Web views can keep the selection in text markers instead.
            if status == .success || status == .noValue,
               let text = markerSelection(candidate), !text.isEmpty {
                return .text(Selection(text: text, viaClipboard: false, editable: editable, bounds: selectionBounds(candidate)))
            }
            current = element(candidate, kAXParentAttribute)
        }
        return sawEmpty ? .empty : .unknown
    }

    /// The rectangle around the selected text. Text views answer through a
    /// character range, web pages through text markers.
    private func selectionBounds(_ target: AXUIElement) -> CGRect? {
        var value: CFTypeRef?
        var range: CFTypeRef?
        if AXUIElementCopyAttributeValue(target, kAXSelectedTextRangeAttribute as CFString, &range) == .success, let range,
           AXUIElementCopyParameterizedAttributeValue(target, kAXBoundsForRangeParameterizedAttribute as CFString, range, &value) == .success,
           let rect = rectangle(value) {
            return rect
        }
        var markers: CFTypeRef?
        if AXUIElementCopyAttributeValue(target, "AXSelectedTextMarkerRange" as CFString, &markers) == .success, let markers,
           AXUIElementCopyParameterizedAttributeValue(target, "AXBoundsForTextMarkerRange" as CFString, markers, &value) == .success,
           let rect = rectangle(value) {
            return rect
        }
        return nil
    }

    private func rectangle(_ value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect), rect.width > 0, rect.height > 0 else { return nil }
        return rect
    }

    private func markerSelection(_ candidate: AXUIElement) -> String? {
        var range: CFTypeRef?
        guard AXUIElementCopyAttributeValue(candidate, "AXSelectedTextMarkerRange" as CFString, &range) == .success,
              let range else { return nil }
        var text: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(candidate, "AXStringForTextMarkerRange" as CFString, range, &text) == .success else {
            return nil
        }
        return text as? String
    }

    private func systemFocusedElement() -> AXUIElement? {
        element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
    }

    private func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func children(_ parent: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(parent, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? [AXUIElement] else { return [] }
        return array
    }

    private func string(_ target: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func isChromiumBrowser(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        let prefixes = [
            "com.google.Chrome", "org.chromium.Chromium", "com.brave.Browser", "com.microsoft.edgemac",
            "company.thebrowser.", "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "ai.perplexity.comet",
            "com.openai.atlas",
        ]
        return prefixes.contains { bundleID.hasPrefix($0) }
    }

    // MARK: - Clipboard route

    private enum CopyItem {
        case enabled(AXUIElement)
        case disabled
        case missing
    }

    private func copyThroughClipboard(app: AXUIElement, pid: pid_t) -> String? {
        let pasteboard = NSPasteboard.general
        guard !pasteboard.glossContainsPrivateContent else { return nil }
        let before = pasteboard.changeCount
        let saved = snapshot(pasteboard)

        switch copyItem(app: app, pid: pid) {
        case .disabled:
            return nil // The app itself says there is nothing to copy.
        case .enabled(let item):
            AXUIElementPerformAction(item, kAXPressAction as CFString)
        case .missing:
            postCommandC()
        }

        var changed = false
        for _ in 0..<35 {
            usleep(10_000)
            if pasteboard.changeCount != before {
                changed = true
                break
            }
        }
        guard changed else { return nil }
        usleep(25_000) // let the app finish writing every flavour
        markOwnChange(pasteboard.changeCount)
        let text = pasteboard.glossContainsPrivateContent ? nil : pasteboard.string(forType: .string)

        restore(pasteboard, saved)
        markOwnChange(pasteboard.changeCount)
        return text
    }

    private func copyItem(app: AXUIElement, pid: pid_t) -> CopyItem {
        if let cached = copyItems[pid] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(cached, kAXEnabledAttribute as CFString, &value) == .success {
                return (value as? Bool ?? true) ? .enabled(cached) : .disabled
            }
            copyItems[pid] = nil
        }
        guard let menuBar = element(app, kAXMenuBarAttribute) else { return .missing }
        let titles = children(menuBar)
        // Edit is nearly always the fourth title; look there first.
        var order = Array(titles.indices.dropFirst())
        if let editIndex = order.firstIndex(of: 3) {
            order.remove(at: editIndex)
            order.insert(3, at: 0)
        }
        for index in order.prefix(8) {
            for menu in children(titles[index]) {
                for item in children(menu) {
                    guard string(item, kAXMenuItemCmdCharAttribute) == "C" else { continue }
                    var modifiers: CFTypeRef?
                    AXUIElementCopyAttributeValue(item, kAXMenuItemCmdModifiersAttribute as CFString, &modifiers)
                    guard (modifiers as? Int ?? 0) == 0 else { continue }
                    copyItems[pid] = item
                    var enabled: CFTypeRef?
                    AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabled)
                    return (enabled as? Bool ?? true) ? .enabled(item) : .disabled
                }
            }
        }
        return .missing
    }

    private func postCommandC() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }

    private func snapshot(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            var flavours: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    flavours[type] = data
                }
            }
            return flavours
        }
    }

    private func restore(_ pasteboard: NSPasteboard, _ saved: [[NSPasteboard.PasteboardType: Data]]) {
        pasteboard.clearContents()
        guard !saved.isEmpty else { return }
        let items = saved.map { flavours -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in flavours {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(items)
    }
}
