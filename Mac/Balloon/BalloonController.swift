import AppKit
import SwiftUI

/// What a balloon is at the moment.
enum BalloonMode {
    /// Open beside the selection. Goes away on Esc or the next selection. A click
    /// elsewhere makes it step back (see-through, out of the pointer's way) or closes it.
    case balloon
    /// Stuck in place: stays above other windows until closed.
    case pinned
    /// A larger reading window that can be resized and can sit behind other windows.
    case window
}

/// One balloon's state, shared between its panel and its SwiftUI content.
@MainActor
final class BalloonState: ObservableObject {
    let cardID: UUID
    @Published var mode: BalloonMode = .balloon
    /// Stepped back as a bar: only the top row shows, with the start of what was selected.
    @Published var bar = false
    /// In a chat shared by several selections, the turn this balloon starts
    /// at: it shows that selection and what follows, not the whole chat.
    var fromTurn: UUID?

    var onClose: (() -> Void)?
    var onPin: (() -> Void)?
    var onExpand: (() -> Void)?
    /// The content reports how tall it wants to be: (fixed parts, scrolling part).
    var onMeasure: ((CGFloat, CGFloat) -> Void)?

    init(cardID: UUID) {
        self.cardID = cardID
    }
}

/// Opens answers beside the selection and looks after the ones that were kept.
@MainActor
final class BalloonController {
    private var current: BalloonPanel?
    private var kept: [UUID: BalloonPanel] = [:]

    /// The balloon that closed last, for the show-or-hide key to bring back where it was.
    private struct Closed {
        let cardID: UUID
        let fromTurn: UUID?
        let frame: NSRect
        let growsDownward: Bool
    }
    private var last: Closed?

    /// Runs only while a balloon is stepped back or being looked at again.
    private var watch: Timer?
    private var fadedAt: Date?
    private var hoverSince: Date?
    private var leftAt: Date?

    static let width: CGFloat = 384
    static let maxScrollHeight: CGFloat = 330
    static let windowSize = NSSize(width: 560, height: 660)

    var hasOpenBalloon: Bool { current != nil }

    /// Shows the card beside `anchor`, a rectangle around the selection in
    /// AppKit screen coordinates. Without one, the pointer stands in.
    func show(cardID: UUID, anchor: CGRect?, fromTurn: UUID? = nil) {
        guard AppModel.shared.mayOpenAnswerWindows else { return }
        dismissCurrent()
        let panel = makePanel(cardID: cardID)
        panel.state.fromTurn = fromTurn
        current = panel

        let pointer = NSEvent.mouseLocation
        let target = anchor ?? CGRect(x: pointer.x, y: pointer.y - 6, width: 1, height: 12)
        let screen = NSScreen.screens.first { $0.frame.intersects(target) } ?? NSScreen.main
        let visible = (screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 10, dy: 10)

        let startHeight: CGFloat = 150
        let x = min(max(target.minX, visible.minX), visible.maxX - Self.width)
        let roomBelow = target.minY - 8 - visible.minY
        let roomAbove = visible.maxY - (target.maxY + 8)
        // Below the selection when there is room for a decent answer, otherwise above it.
        if roomBelow >= 300 || roomBelow >= roomAbove {
            panel.growsDownward = true
            panel.setFrame(NSRect(x: x, y: target.minY - 8 - startHeight, width: Self.width, height: startHeight), display: false)
        } else {
            panel.growsDownward = false
            panel.setFrame(NSRect(x: x, y: target.maxY + 8, width: Self.width, height: startHeight), display: false)
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            panel.animator().alphaValue = 1
        }
    }

    /// Opens a card from history as a reading window in the middle of the screen.
    func open(cardID: UUID) {
        guard AppModel.shared.mayOpenAnswerWindows else { return }
        if let existing = kept[cardID] {
            existing.orderFrontRegardless()
            return
        }
        if current?.state.cardID == cardID { dismissCurrent() }
        let panel = makePanel(cardID: cardID)
        kept[cardID] = panel
        panel.state.mode = .window
        applyMode(panel)
        let visible = (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        let size = Self.windowSize
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                              width: size.width, height: min(size.height, visible.height - 40)), display: true)
        panel.orderFrontRegardless()
    }

    /// Closes the balloon that was not pinned or expanded.
    /// Scrolls the answer in the balloon that is open, or in the only kept card, by most of a screenful.
    func scroll(_ nudge: Nudge) {
        // Scrolling a stepped-back answer from the keyboard is asking to read it.
        if let panel = current, panel.isFaded { wake(panel, peek: false) }
        guard let panel = current ?? (kept.count == 1 ? kept.values.first : kept.values.first { $0.isKeyWindow }),
              let scrollView = Self.mainScrollView(in: panel.contentView),
              let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let limit = max(0, document.frame.height - clip.bounds.height)
        let page = max(80, clip.bounds.height * 0.6)
        var y = clip.bounds.origin.y
        switch nudge {
        case .down: y = min(limit, y + page)
        case .up: y = max(0, y - page)
        case .top: y = 0
        case .bottom: y = limit
        case .next, .previous: return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
        }
        scrollView.reflectScrolledClipView(clip)
    }

    /// The scroll view holding the answer: the tallest one in the window. The
    /// rows of buttons and the code blocks scroll sideways in smaller ones.
    private static func mainScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        var best: NSScrollView?
        var queue = [view]
        while let next = queue.popLast() {
            if let scrollView = next as? NSScrollView, scrollView.frame.height > (best?.frame.height ?? 0) {
                best = scrollView
            }
            queue.append(contentsOf: next.subviews)
        }
        return best
    }

    func dismissCurrent() {
        guard let panel = current else { return }
        current = nil
        remember(panel)
        panel.orderOut(nil)
        stopWatching()
    }

    // MARK: - Stepping back

    /// How see-through a stepped-back balloon is. At 0.25 the text under it still reads;
    /// at 0.35 and above the two layers of text get in each other's way.
    static var fadedOpacity: CGFloat { CGFloat(min(0.8, max(0.15, tuned("balloonFadeOpacity") ?? 0.25))) }
    /// The same for one that stepped back as a bar. It covers one line, so it can stay easier to see.
    static var barOpacity: CGFloat { CGFloat(min(1, max(0.3, tuned("balloonBarOpacity") ?? 0.6))) }
    static let barHeight: CGFloat = 36
    /// The pointer rests on a stepped-back balloon this long before it comes back.
    static var hoverDelay: TimeInterval { max(0, tuned("balloonHoverDelay") ?? 0.3) }
    /// A balloon brought back by the pointer steps back again this long after the pointer leaves.
    static var leaveDelay: TimeInterval { max(0, tuned("balloonLeaveDelay") ?? 0.6) }
    /// A stepped-back balloon nobody returned to closes after this long.
    static var fadedLifetime: TimeInterval { max(1, tuned("balloonFadeLifetime") ?? 180) }

    private static func tuned(_ key: String) -> Double? {
        UserDefaults.standard.object(forKey: key) == nil ? nil : UserDefaults.standard.double(forKey: key)
    }

    /// A click landed somewhere else: the open balloon steps back, or closes if that is the setting.
    func clickedElsewhere() {
        guard let panel = current else { return }
        if AppModel.shared.clickElsewhere == .close {
            dismissCurrent()
        } else {
            fade(panel)
        }
    }

    /// The setting changed: a balloon that already stepped back comes forward, so the new choice shows on the next click.
    func clickElsewhereChanged() {
        if let panel = current, panel.isFaded { wake(panel, peek: false) }
    }

    /// The show-or-hide key: a stepped-back balloon comes back, an open one steps
    /// back (or closes), and with none open the last one returns where it was.
    func toggleCurrent() {
        guard let panel = current else {
            reopenLast()
            return
        }
        if panel.isFaded {
            wake(panel, peek: false)
        } else if AppModel.shared.clickElsewhere == .close {
            dismissCurrent()
        } else {
            fade(panel)
        }
    }

    /// See-through, and out of the pointer's way: clicks and scrolling go to whatever is under it.
    private func fade(_ panel: BalloonPanel) {
        guard !panel.isFaded, panel.state.mode == .balloon else { return }
        panel.isFaded = true
        panel.peeking = false
        panel.ignoresMouseEvents = true
        fadedAt = Date()
        hoverSince = nil
        leftAt = nil
        if AppModel.shared.clickElsewhere == .bar {
            panel.fullHeight = panel.frame.height
            panel.state.bar = true
            // The content holds the window to at least its header and footer. The footer folds
            // away once the view has taken in the change, so the window is sized after that.
            for wait in [0, 0.05, 0.15] {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak panel] in
                    guard let panel, panel.state.bar, panel.frame.height > Self.barHeight + 0.5 else { return }
                    panel.contentView?.layoutSubtreeIfNeeded()
                    panel.fit(height: Self.barHeight)
                }
            }
            setAlpha(panel, Self.barOpacity)
        } else {
            setAlpha(panel, Self.fadedOpacity)
        }
        startWatching()
    }

    /// Back to a balloon that can be read and clicked. A peek (the pointer came to rest
    /// on it) steps back again when the pointer leaves, unless the balloon was used.
    private func wake(_ panel: BalloonPanel, peek: Bool) {
        guard panel.isFaded else { return }
        panel.isFaded = false
        panel.peeking = peek
        panel.ignoresMouseEvents = false
        fadedAt = nil
        hoverSince = nil
        leftAt = nil
        if panel.state.bar {
            panel.state.bar = false
            panel.fit(height: panel.fullHeight ?? 150)
            panel.fullHeight = nil
        }
        setAlpha(panel, 1)
        if !peek { stopWatching() }
    }

    private func setAlpha(_ panel: BalloonPanel, _ alpha: CGFloat) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = alpha
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = alpha
        }
    }

    private func startWatching() {
        guard watch == nil else { return }
        // A stepped-back balloon hears nothing from the mouse, so the pointer is looked up instead.
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.look() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    private func stopWatching() {
        watch?.invalidate()
        watch = nil
        fadedAt = nil
        hoverSince = nil
        leftAt = nil
    }

    private func look() {
        guard let panel = current, panel.isFaded || panel.peeking else {
            stopWatching()
            return
        }
        let now = Date()
        let inside = panel.frame.contains(Self.pointer)
        if panel.isFaded {
            if let fadedAt, now.timeIntervalSince(fadedAt) >= Self.fadedLifetime {
                dismissCurrent()
            } else if !inside || NSEvent.pressedMouseButtons != 0 {
                // A drag passing over it (a selection being made) is not a visit.
                hoverSince = nil
            } else if let since = hoverSince {
                if now.timeIntervalSince(since) >= Self.hoverDelay { wake(panel, peek: true) }
            } else {
                hoverSince = now
            }
        } else if inside || panel.isKeyWindow {
            leftAt = nil
        } else if let left = leftAt {
            if now.timeIntervalSince(left) >= Self.leaveDelay { fade(panel) }
        } else {
            leftAt = now
        }
    }

    private static var pointer: CGPoint {
        return NSEvent.mouseLocation
    }

    private func remember(_ panel: BalloonPanel) {
        guard panel.state.mode == .balloon else { return }
        var frame = panel.frame
        if panel.state.bar, let height = panel.fullHeight {
            // Closed while it was a bar: it comes back as the balloon it was.
            if panel.growsDownward { frame.origin.y = frame.maxY - height }
            frame.size.height = height
        }
        last = Closed(cardID: panel.state.cardID, fromTurn: panel.state.fromTurn,
                      frame: frame, growsDownward: panel.growsDownward)
    }

    private func reopenLast() {
        guard AppModel.shared.mayOpenAnswerWindows, let last,
              AppModel.shared.store.card(last.cardID) != nil, kept[last.cardID] == nil else { return }
        // The display it was on may be gone: then it opens at the pointer like a new one.
        guard NSScreen.screens.contains(where: { $0.visibleFrame.intersects(last.frame) }) else {
            show(cardID: last.cardID, anchor: nil, fromTurn: last.fromTurn)
            return
        }
        let panel = makePanel(cardID: last.cardID)
        panel.state.fromTurn = last.fromTurn
        panel.growsDownward = last.growsDownward
        panel.setFrame(last.frame, display: false)
        current = panel
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        setAlpha(panel, 1)
    }


    func closeAll() {
        dismissCurrent()
        kept.values.forEach { $0.orderOut(nil) }
        kept = [:]
    }

    /// The card was deleted: nothing should keep showing it.
    func forget(_ ids: [UUID]) {
        for id in ids {
            if current?.state.cardID == id { dismissCurrent() }
            kept[id]?.orderOut(nil)
            kept[id] = nil
            if last?.cardID == id { last = nil }
        }
    }

    // MARK: - Panels

    private func makePanel(cardID: UUID) -> BalloonPanel {
        let state = BalloonState(cardID: cardID)
        let panel = BalloonPanel(state: state)
        state.onClose = { [weak self, weak panel] in
            guard let self, let panel else { return }
            if self.current === panel {
                self.current = nil
                self.remember(panel)
                self.stopWatching()
            }
            if self.kept[cardID] === panel { self.kept[cardID] = nil }
            panel.orderOut(nil)
        }
        state.onPin = { [weak self, weak panel] in
            guard let self, let panel else { return }
            if panel.state.mode == .pinned {
                // Unpinned, it is an ordinary balloon again: Esc, the next selection or a click elsewhere deal with it.
                if self.kept[cardID] === panel { self.kept[cardID] = nil }
                if self.current !== panel {
                    self.dismissCurrent()
                    self.current = panel
                }
                panel.state.mode = .balloon
                self.applyMode(panel)
                return
            }
            self.keep(panel)
            panel.state.mode = .pinned
            self.applyMode(panel)
        }
        state.onExpand = { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.keep(panel)
            let wasWindow = panel.state.mode == .window
            panel.state.mode = wasWindow ? .pinned : .window
            self.applyMode(panel)
            if !wasWindow {
                self.grow(panel, to: Self.windowSize)
            }
        }
        state.onMeasure = { [weak panel] chrome, content in
            guard let panel, panel.state.mode != .window else { return }
            let height = max(96, chrome + min(content, BalloonController.maxScrollHeight))
            // A bar keeps its size; the answer may still be arriving, so the size to return to is kept current.
            if panel.state.bar {
                panel.fullHeight = height
            } else {
                panel.fit(height: height)
            }
        }
        return panel
    }

    private func keep(_ panel: BalloonPanel) {
        if current === panel {
            current = nil
            panel.peeking = false
            stopWatching()
        }
        let previous = kept.updateValue(panel, forKey: panel.state.cardID)
        if previous !== panel { previous?.orderOut(nil) }
    }

    private func applyMode(_ panel: BalloonPanel) {
        switch panel.state.mode {
        case .balloon, .pinned:
            panel.level = .floating
            panel.styleMask.remove(.resizable)
        case .window:
            panel.level = .normal
            panel.styleMask.insert(.resizable)
            panel.minSize = NSSize(width: 380, height: 300)
        }
    }

    /// Grows a balloon into a window from where it is, kept on screen.
    private func grow(_ panel: BalloonPanel, to size: NSSize) {
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame.insetBy(dx: 10, dy: 10)
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height = min(size.height, visible.height)
        var frame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - height, width: size.width, height: height)
        frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        panel.setFrame(frame, display: true, animate: true)
    }
}

/// Requests capture exclusion on macOS versions and capture paths that honor the window sharing setting.
/// Phone-only delivery closes answer windows independently of this preference.
///
/// A window follows the reader's choice itself, not the plan. The plan decides
/// whether answers open at all while that choice is on (`AppModel.pausedForHiding`),
/// so the end of a plan can close a window but can never make a hidden one visible.
@MainActor
enum CapturePrivacy {
    private static let surfaces = NSHashTable<NSWindow>.weakObjects()

    static func adopt(_ window: NSWindow) {
        surfaces.add(window)
        window.sharingType = AppModel.shared.hideFromCapture ? .none : .readOnly
    }

    /// The setting changed: bring the windows that are open now in line.
    static func refresh(hidden: Bool) {
        for window in surfaces.allObjects { window.sharingType = hidden ? .none : .readOnly }
    }
}

/// A borderless floating panel. It never makes Glossbeam the active app, so
/// the app you selected in keeps its focus and its selection; it becomes the
/// key window only when you click into the follow-up box.
final class BalloonPanel: NSPanel {
    let state: BalloonState
    /// True when the balloon sits under the selection and grows down from its top edge.
    var growsDownward = true
    /// Stepped back after a click elsewhere: see-through, and the mouse passes through it.
    var isFaded = false
    /// Brought back by the pointer resting on it. It steps back again when the pointer
    /// leaves, unless it was clicked, scrolled or typed in meanwhile.
    var peeking = false
    /// While it is a bar: the height to return to.
    var fullHeight: CGFloat?

    init(state: BalloonState) {
        self.state = state
        super.init(contentRect: NSRect(x: 0, y: 0, width: BalloonController.width, height: 150),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: BalloonView(state: state).glossMacLayoutDirection())
        host.autoresizingMask = [.width, .height]
        contentView = host
        CapturePrivacy.adopt(self)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown: peeking = false
        default: break
        }
        super.sendEvent(event)
    }

    /// Esc while typing a follow-up: an unkept balloon closes, a kept one just lets go of the keyboard.
    override func cancelOperation(_ sender: Any?) {
        if state.mode == .balloon {
            state.onClose?()
        } else {
            makeFirstResponder(nil)
            resignKey()
        }
    }

    /// Resizes to the content, holding the edge nearest the selection still.
    func fit(height: CGFloat) {
        guard abs(frame.height - height) > 0.5 else { return }
        var next = frame
        next.size.height = height
        if growsDownward { next.origin.y = frame.maxY - height }
        if let visible = (screen ?? NSScreen.main)?.visibleFrame {
            if next.minY < visible.minY + 6 { next.origin.y = visible.minY + 6 }
            if next.maxY > visible.maxY - 6 { next.origin.y = visible.maxY - 6 - height }
        }
        setFrame(next, display: true)
    }
}
