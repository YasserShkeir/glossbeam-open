import AppKit
import SwiftUI

/// The small "Send" button that appears beside a selection when sending
/// needs a confirm. It floats above other apps without taking focus from
/// them, so the selection it belongs to stays exactly as it was.
@MainActor
final class ConfirmBubble {
    /// Called when the button goes away without being clicked.
    var onExpire: (() -> Void)?

    private var panel: NSPanel?
    private var expiry: DispatchWorkItem?
    private var onConfirm: (() -> Void)?

    var isShowing: Bool { panel != nil }

    /// `point` is in screen coordinates measured from the bottom left, as
    /// `NSEvent.mouseLocation` gives them.
    func show(near point: NSPoint, lifetime: TimeInterval = 5, onConfirm: @escaping () -> Void) {
        hide()
        self.onConfirm = onConfirm

        let host = FirstMouseHostingView(rootView: BubbleView { [weak self] in self?.confirm() }.glossMacLayoutDirection())
        let size = host.fittingSize
        let panel = BubblePanel(contentRect: NSRect(origin: .zero, size: size),
                                styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.contentView = host
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        CapturePrivacy.adopt(panel)

        // Up and to the right of the pointer, kept on the screen it is on.
        var origin = NSPoint(x: point.x + 10, y: point.y + 12)
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
            origin.y = min(max(origin.y, visible.minY + 4), visible.maxY - size.height - 4)
        }
        panel.setFrameOrigin(origin)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        self.panel = panel

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.expire() }
        }
        expiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime, execute: work)
    }

    func hide() {
        expiry?.cancel()
        expiry = nil
        panel?.orderOut(nil)
        panel = nil
        onConfirm = nil
    }

    private func confirm() {
        let action = onConfirm
        hide()
        action?()
    }

    private func expire() {
        guard panel != nil else { return }
        hide()
        onExpire?()
    }
}

private final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Lets the very first click on the button count, even though the panel is
/// never the key window.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct BubbleView: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "highlighter")
                    .font(.system(size: 12, weight: .semibold))
                Text("Send")
                    .font(.system(size: 13, weight: .semibold))
            }
            .foregroundStyle(MacTheme.markerInk)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(MacTheme.marker, in: Capsule())
            .overlay(Capsule().strokeBorder(.black.opacity(0.14)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(3)
        .help("Get an answer for this selection")
    }
}
