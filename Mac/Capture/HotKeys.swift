import AppKit
import Carbon.HIToolbox

/// Global hotkeys through Carbon, which needs no privacy permission.
@MainActor
final class HotKeys {
    static let shared = HotKeys()

    private struct Entry {
        var reference: EventHotKeyRef
        var modifiers: Int
        var repeats: Bool
        var handler: () -> Void
    }

    private var entries: [UInt32: Entry] = [:]
    private var installed = false

    /// The key being held, when it is one that repeats.
    private var held: UInt32?
    private var repeatTimer: Timer?
    private var repeatsLeft = 0

    /// `modifiers` uses Carbon masks: cmdKey, optionKey, controlKey, shiftKey.
    /// With `repeats`, the handler keeps firing while the keys are held down.
    func register(id: UInt32, keyCode: Int, modifiers: Int, repeats: Bool = false, handler: @escaping () -> Void) {
        installHandlerIfNeeded()
        unregister([id])
        var reference: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x474C_5353), id: id) // 'GLSS'
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                                         GetApplicationEventTarget(), 0, &reference)
        if status == noErr, let reference {
            entries[id] = Entry(reference: reference, modifiers: modifiers, repeats: repeats, handler: handler)
        } else {
            glossLog.error("shortcut \(id, privacy: .public) could not be registered (status \(status, privacy: .public))")
        }
    }

    /// Whether a shortcut was accepted by the system.
    func isRegistered(_ id: UInt32) -> Bool { entries[id] != nil }

    func unregister(_ ids: [UInt32]) {
        for id in ids {
            guard let entry = entries.removeValue(forKey: id) else { continue }
            UnregisterEventHotKey(entry.reference)
            if held == id { stopRepeating() }
        }
    }

    fileprivate func pressed(_ id: UInt32) {
        guard let entry = entries[id] else { return }
        entry.handler()
        guard entry.repeats else { return }
        stopRepeating()
        held = id
        repeatsLeft = 60
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
            MainActor.assumeIsolated { HotKeys.shared.repeatHeld() }
        }
    }

    fileprivate func released(_ id: UInt32) {
        if held == id { stopRepeating() }
    }

    private func repeatHeld() {
        // The release can go missing (the modifiers let go first, or another
        // app took the keyboard), so the keys are checked again on every beat.
        guard let id = held, let entry = entries[id], repeatsLeft > 0, Self.modifiersAreDown(entry.modifiers) else {
            stopRepeating()
            return
        }
        repeatsLeft -= 1
        entry.handler()
    }

    private func stopRepeating() {
        repeatTimer?.invalidate()
        repeatTimer = nil
        held = nil
    }

    private static func modifiersAreDown(_ carbon: Int) -> Bool {
        let flags = NSEvent.modifierFlags
        if carbon & controlKey != 0, !flags.contains(.control) { return false }
        if carbon & optionKey != 0, !flags.contains(.option) { return false }
        if carbon & cmdKey != 0, !flags.contains(.command) { return false }
        if carbon & shiftKey != 0, !flags.contains(.shift) { return false }
        return true
    }

    private func installHandlerIfNeeded() {
        guard !installed else { return }
        installed = true
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr else { return status }
            let id = hotKeyID.id
            let isRelease = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if isRelease { HotKeys.shared.released(id) } else { HotKeys.shared.pressed(id) }
                }
            }
            return noErr
        }, 2, &specs, nil, nil)
    }
}
