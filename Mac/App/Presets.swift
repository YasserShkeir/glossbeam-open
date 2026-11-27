import AppKit
import SwiftUI

/// A mode: a named bundle of the settings that decide how Glossbeam is used.
/// Picking one sets them all at once. (The Auto / Explain / Translate choice
/// is labelled "When I select something" on screen, so "mode" is free for this.)
struct Preset: Codable, Identifiable, Equatable {
    /// Everything a mode sets. Model, languages, keys and app lists are left
    /// alone: they describe the person, not the way of working.
    struct Values: Codable, Equatable {
        var balloon: Bool
        var menuBarIcon: Bool
        var sendTrigger: SendTrigger
        var chatPerSelection: Bool
        var style: AnswerStyle
        var action: GlossMode
        var depth: String
        var motion: Bool
        var memory: Bool
    }

    var id: String
    var name: String
    var symbol: String
    var blurb: String
    var values: Values

    /// The name and description to show. Built-in modes are stored in English and translated here; a person's own are shown as typed.
    var shownName: String { isBuiltIn ? LK(name) : name }
    var shownBlurb: String { isBuiltIn ? LK(blurb) : (blurb.isEmpty ? L("Your own mode.") : blurb) }

    /// The mode as it shipped, for the ones that did.
    var original: Preset? { Self.builtIn.first { $0.id == id } }
    var isBuiltIn: Bool { original != nil }
    /// A built-in mode whose settings the person has replaced with their own.
    var isChanged: Bool { original.map { $0.values != values } ?? false }

    static let builtIn: [Preset] = [
        Preset(id: "balloon", name: "Balloon", symbol: "text.bubble",
               blurb: "Everyday reading. The answer opens beside what you select.",
               values: Values(balloon: true, menuBarIcon: true, sendTrigger: .immediately, chatPerSelection: true,
                              style: .standard, action: .auto, depth: "quick", motion: true, memory: true)),
        Preset(id: "silent", name: "Silent", symbol: "moon",
               blurb: "Nothing shows on this Mac. Answers go to your iPhone or iPad, in one running chat.",
               values: Values(balloon: false, menuBarIcon: false, sendTrigger: .immediately, chatPerSelection: false,
                              style: .adhd, action: .auto, depth: "quick", motion: true, memory: true)),
        Preset(id: "study", name: "Study", symbol: "graduationcap",
               blurb: "Working through one subject. Answers build on each other and end with a question to check yourself.",
               values: Values(balloon: true, menuBarIcon: true, sendTrigger: .immediately, chatPerSelection: false,
                              style: .tutor, action: .explain, depth: "balanced", motion: true, memory: true)),
        Preset(id: "ondemand", name: "On demand", symbol: "hand.tap",
               blurb: "For contracts and private documents. Nothing is read until you press the send key.",
               values: Values(balloon: true, menuBarIcon: true, sendTrigger: .key, chatPerSelection: true,
                              style: .standard, action: .auto, depth: "quick", motion: true, memory: true)),
        Preset(id: "presenting", name: "Presenting", symbol: "rectangle.on.rectangle.slash",
               blurb: "For sharing your screen. Nothing shows on this Mac and nothing is read until you press the send key.",
               values: Values(balloon: false, menuBarIcon: false, sendTrigger: .key, chatPerSelection: true,
                              style: .standard, action: .auto, depth: "quick", motion: true, memory: true)),
    ]
}

extension Preset.Values {
    /// What the mode does, in the order a person would ask about it.
    var summary: String {
        var parts = [balloon ? L("Balloon on this Mac") : L("iPhone or iPad only")]
        switch sendTrigger {
        case .immediately: parts.append(L("sends right away"))
        case .confirm: parts.append(L("sends after you confirm"))
        case .key: parts.append(L("sends only on the key"))
        }
        parts.append(chatPerSelection ? L("new chat each time") : L("one running chat"))
        parts.append(L("\(style.title) style"))
        if action != .auto { parts.append(action.title) }
        if depth == "balanced" { parts.append(L("Balanced depth")) }
        if depth == "deep" { parts.append(L("Deep depth")) }
        if !motion { parts.append(L("no animations")) }
        if !memory { parts.append(L("memory off")) }
        if !menuBarIcon { parts.append(L("menu bar icon hidden")) }
        return parts.joined(separator: " · ")
    }
}

/// Announces a keyboard mode change while answers are shown on the Mac.
@MainActor
final class ModeHUD {
    static let shared = ModeHUD()

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func show(name: String, symbol: String, detail: String) {
        hide()

        let view = NSHostingView(rootView: HUDView(name: name, symbol: symbol, detail: detail).glossMacLayoutDirection())
        let size = view.fittingSize
        let created = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.level = .statusBar
        created.ignoresMouseEvents = true
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.contentView = view
        CapturePrivacy.adopt(created)

        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        created.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 120))
        created.alphaValue = 0
        created.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { $0.duration = 0.12; created.animator().alphaValue = 1 }
        panel = created

        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled, let self, self.panel === created else { return }
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; created.animator().alphaValue = 0 },
                                                 completionHandler: { created.orderOut(nil) })
        }
    }
}

struct HUDView: View {
    let name: String
    let symbol: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(MacTheme.markerInk)
                .frame(width: 40, height: 40)
                .background(MacTheme.marker, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 15, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
        .fixedSize()
    }
}
