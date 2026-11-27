import AppKit

/// Watches the mouse, system-wide, for the gestures that select text: a drag,
/// a double or triple click, a shift-click. It does not read anything itself;
/// it tells the model when a selection has probably just changed.
@MainActor
final class SelectionWatcher {
    struct Trigger {
        enum Kind {
            /// The button has just gone down. Pressing in text drops the old
            /// selection, so this is the moment to notice that it changed.
            case press
            /// The button came up after a plain click.
            case click
            /// The button came up after a gesture that selects text.
            case gesture
        }

        var kind: Kind
        /// Whether the pointer was a text cursor. nil when the system would not say.
        var textCursor: Bool?
        /// The clipboard's change count when the button went down. Terminal
        /// programs that draw their own selection often copy it on release,
        /// which is the only trace of it the Mac ever sees.
        var clipboardAtPress = NSPasteboard.general.changeCount

        var isSelectionGesture: Bool { kind == .gesture }
    }

    enum Activity {
        /// A key went down; the number is its key code (53 is Esc).
        case key(UInt16)
        case scroll
    }

    var onTrigger: ((Trigger) -> Void)?
    /// The user typed or scrolled: whatever was waiting to be sent is stale.
    var onActivity: ((Activity) -> Void)?
    /// The chosen modifier key was tapped twice on its own.
    var onDoubleTap: (() -> Void)?
    /// Which modifier counts for the double-tap. nil switches it off.
    var doubleTapModifier: NSEvent.ModifierFlags?

    private var modifierDownAt: Date?
    private var modifierTapClean = false
    private var lastModifierTapAt: Date?

    private var monitors: [Any] = []
    private var downPoint = CGPoint.zero
    private var downTextCursor: Bool?
    private var downClipboard = NSPasteboard.general.changeCount
    private var pending: DispatchWorkItem?
    private var pressProbe: DispatchWorkItem?

    var isRunning: Bool { !monitors.isEmpty }

    func start() {
        guard monitors.isEmpty else { return }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.mouseDown() }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] event in
            let clicks = event.clickCount
            let shift = event.modifierFlags.contains(.shift)
            MainActor.assumeIsolated { self?.mouseUp(clicks: clicks, shift: shift) }
        }) {
            monitors.append(monitor)
        }
        // The Mac App Store edition watches the mouse only, to close a balloon
        // on a click elsewhere. It asks for no keystrokes.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            let code = event.keyCode
            MainActor.assumeIsolated {
                self?.modifierTapClean = false
                self?.lastModifierTapAt = nil
                self?.onActivity?(.key(code))
            }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            let flags = event.modifierFlags.intersection([.option, .command, .control, .shift])
            MainActor.assumeIsolated { self?.modifiersChanged(flags) }
        }) {
            monitors.append(monitor)
        }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.onActivity?(.scroll) }
        }) {
            monitors.append(monitor)
        }
    }

    /// Two quick taps of the chosen modifier, with nothing else pressed in
    /// between, count as the send key.
    private func modifiersChanged(_ flags: NSEvent.ModifierFlags) {
        guard let target = doubleTapModifier else { return }
        let now = Date()
        if flags == target {
            modifierDownAt = now
            modifierTapClean = true
        } else if flags.isEmpty, let down = modifierDownAt {
            modifierDownAt = nil
            guard modifierTapClean, now.timeIntervalSince(down) < 0.3 else {
                lastModifierTapAt = nil
                return
            }
            if let last = lastModifierTapAt, now.timeIntervalSince(last) < 0.45 {
                lastModifierTapAt = nil
                onDoubleTap?()
            } else {
                lastModifierTapAt = now
            }
        } else {
            // Another modifier joined in: this is a shortcut, not a tap.
            modifierTapClean = false
            lastModifierTapAt = nil
        }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        pending?.cancel()
        pending = nil
        pressProbe?.cancel()
        pressProbe = nil
    }

    private func mouseDown() {
        modifierTapClean = false
        lastModifierTapAt = nil
        pending?.cancel()
        downPoint = NSEvent.mouseLocation
        downTextCursor = CursorProbe.isTextCursor()
        downClipboard = NSPasteboard.general.changeCount

        // A moment after the press, ask what is selected now. If the old
        // selection is gone, whatever is selected at release is a new
        // selection, even when it is the same text as last time.
        pressProbe?.cancel()
        let probe = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.onTrigger?(Trigger(kind: .press, textCursor: nil)) }
        }
        pressProbe = probe
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: probe)
    }

    private func mouseUp(clicks: Int, shift: Bool) {
        let up = NSEvent.mouseLocation
        let distance = hypot(up.x - downPoint.x, up.y - downPoint.y)
        let dragged = distance > 4
        let gesture = dragged || clicks >= 2 || shift

        // The pointer often turns back into an arrow the moment a drag ends
        // outside the text, so either end of the gesture counts.
        let upTextCursor = CursorProbe.isTextCursor()
        let textCursor: Bool?
        switch (downTextCursor, upTextCursor) {
        case (true, _), (_, true): textCursor = true
        case (nil, _), (_, nil): textCursor = nil
        default: textCursor = false
        }

        // A double click may be the start of a triple click. Wait a beat
        // before reading so a paragraph does not arrive as "word, paragraph".
        let delay = (clicks == 2 && !dragged) ? 0.32 : 0.12
        let trigger = Trigger(kind: gesture ? .gesture : .click, textCursor: textCursor, clipboardAtPress: downClipboard)

        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.onTrigger?(trigger) }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

enum CursorProbe {
    /// True when the system pointer looks like an I-beam: tall, narrow, with
    /// its hot spot near the middle. Works at any pointer size.
    static func isTextCursor() -> Bool? {
        guard let cursor = NSCursor.currentSystem else { return nil }
        let size = cursor.image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let hotX = cursor.hotSpot.x / size.width
        let hotY = cursor.hotSpot.y / size.height
        return size.width / size.height < 0.62 && abs(hotX - 0.5) < 0.22 && abs(hotY - 0.5) < 0.22
    }
}
