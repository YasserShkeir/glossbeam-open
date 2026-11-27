import AppKit
import SwiftUI

/// A small box for typing to Glossbeam from anywhere on the Mac (⌃⌥T): say
/// what you are working on and how you want answers, or just ask something.
@MainActor
final class TellPanel: NSObject, NSWindowDelegate {
    static let shared = TellPanel()

    private var panel: KeyPanel?

    func toggle() {
        if panel != nil { close() } else { show() }
    }

    func show() {
        close()
        let view = NSHostingView(rootView: TellView(onSend: { [weak self] text in
            self?.close()
            AppModel.shared.tell(text)
        }, onCancel: { [weak self] in self?.close() }).glossMacLayoutDirection())
        let size = NSSize(width: 520, height: view.fittingSize.height)
        let created = KeyPanel(contentRect: NSRect(origin: .zero, size: size),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.contentView = view
        created.delegate = self
        CapturePrivacy.adopt(created)

        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        created.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - visible.height * 0.3))
        panel = created
        created.makeKeyAndOrderFront(nil)
        // SwiftUI's own focus request is ignored while the panel is still
        // becoming key, so the field is made first responder directly, once
        // now and once after the panel has settled.
        for delay in [0.0, 0.15] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak created] in
                guard let created, created.isVisible, !(created.firstResponder is NSTextView),
                      let field = Self.textField(in: created.contentView) else { return }
                created.makeFirstResponder(field)
            }
        }
    }

    private static func textField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.isEditable { return field }
        for child in view.subviews {
            if let found = textField(in: child) { return found }
        }
        return nil
    }

    func close() {
        guard let open = panel else { return }
        panel = nil
        open.delegate = nil
        open.orderOut(nil)
    }

    /// A click anywhere else puts it away.
    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

/// A borderless panel that can still take the keyboard.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct TellView: View {
    var onSend: (String) -> Void
    var onCancel: () -> Void

    @ObservedObject private var model = AppModel.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "highlighter")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(MacTheme.markerInk)
                    .frame(width: 30, height: 30)
                    .background(MacTheme.marker, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                TextField("Tell Glossbeam what you are working on, or ask it anything", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($focused)
                    .onSubmit(send)
            }
            Text(verbatim: model.standingNotes.isEmpty
                 ? L("For example: \"I'm solving practice problems. Give me the solution in Python with comments.\" It is kept until you say otherwise.")
                 : L("Noted so far: \(model.standingNotes.joined(separator: " · "))"))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 520, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .onAppear { focused = true }
        .onExitCommand(perform: onCancel)
    }

    private func send() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return onCancel() }
        onSend(trimmed)
    }
}
