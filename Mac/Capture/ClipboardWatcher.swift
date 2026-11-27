import AppKit

extension NSPasteboard {
    /// Password managers and other apps mark clipboard entries that should stay private.
    var glossContainsPrivateContent: Bool {
        (types ?? []).contains {
            $0.rawValue == "org.nspasteboard.ConcealedType" || $0.rawValue == "org.nspasteboard.TransientType"
        }
    }
}

/// Two optional triggers. Every copy: send whatever the user copies with ⌘C.
/// Copy twice: ⌘C pressed twice in a row is asking for the selection to be sent.
@MainActor
final class ClipboardWatcher {
    var onCopy: ((String) -> Void)?
    /// ⌘C pressed twice, a moment apart. nil switches the gesture off.
    var onDoubleCopy: ((String) -> Void)?
    /// False while only "copy twice" is wanted: a single copy is then never read.
    var wantsEveryCopy = true
    /// Returns true for clipboard changes Glossbeam made itself.
    var isOwnChange: ((Int) -> Bool)?

    private var timer: Timer?
    private var interval: TimeInterval = 0
    private var lastChangeCount = NSPasteboard.general.changeCount
    private var lastChangeAt = Date.distantPast

    /// Two copies this far apart are one person pressing ⌘C twice. Closer
    /// than that is one app writing the clipboard in two steps.
    static let doubleCopyGap: ClosedRange<TimeInterval> = 0.09...0.9

    var isRunning: Bool { timer != nil }

    /// `quick` looks often enough to tell two copies apart. It only compares a
    /// counter; the clipboard's contents are not read until a trigger fires.
    func start(quick: Bool = false) {
        let wanted: TimeInterval = quick ? 0.05 : 0.35
        if timer != nil, wanted == interval { return }
        stop()
        interval = wanted
        lastChangeCount = NSPasteboard.general.changeCount
        lastChangeAt = .distantPast
        let timer = Timer.scheduledTimer(withTimeInterval: wanted, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = wanted / 5
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        let changeCount = pasteboard.changeCount
        guard changeCount != lastChangeCount else { return }
        lastChangeCount = changeCount
        if isOwnChange?(changeCount) == true { return }

        let now = Date()
        let gap = now.timeIntervalSince(lastChangeAt)
        lastChangeAt = now
        if let onDoubleCopy, Self.doubleCopyGap.contains(gap) {
            lastChangeAt = .distantPast // a third press starts over
            if let text = Self.text(on: pasteboard) { onDoubleCopy(text) }
            return
        }
        guard wantsEveryCopy, let text = Self.text(on: pasteboard) else { return }
        onCopy?(text)
    }

    private static func text(on pasteboard: NSPasteboard) -> String? {
        guard !pasteboard.glossContainsPrivateContent else { return nil }
        return pasteboard.string(forType: .string)
    }
}
