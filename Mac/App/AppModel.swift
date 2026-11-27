import AppKit
import Carbon.HIToolbox
import Combine
import Foundation
import os
import SwiftUI

/// Diagnostics only: counts, names and timings, never the selected text.
/// Follow along with:  log stream --level info --predicate 'subsystem == "app.glossbeam"'
/// (the open edition logs as "app.glossbeam.open")
let glossLog = Logger(subsystem: "app.glossbeam.open", category: "mac")

/// The Mac app's brain: owns the settings, watches for selections, asks Claude,
/// and keeps every connected phone up to date.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    /// Where answers come from.
    enum EngineKind: String, Identifiable {
        /// The person's own Anthropic API key.
        case apiKey
        /// The person's own OpenAI API key. Not in the official app: the open edition and personal builds.
        case openAIKey
        /// The person's own ChatGPT plan, through "Continue with ChatGPT". The same builds as the key.
        case chatGPTPlan

        var id: String { rawValue }

        /// Whose model this way of answering reaches.
        var provider: AnswerProvider { self == .openAIKey || self == .chatGPTPlan ? .openai : .anthropic }

        var title: String {
            switch self {
            case .apiKey: return L("My Anthropic API key")
            case .openAIKey: return L("My OpenAI API key")
            case .chatGPTPlan: return L("My ChatGPT plan")
            }
        }

        /// A short name for the phone: "Glossbeam · Sonnet 5.5".
        var label: String {
            switch self {
            case .apiKey: return L("API key")
            case .openAIKey: return L("API key")
            case .chatGPTPlan: return L("ChatGPT plan")
            }
        }

        @MainActor static var available: [EngineKind] {
            var engines: [EngineKind] = [.apiKey]
            engines.append(.openAIKey)
            engines.append(.chatGPTPlan)
            return engines
        }
    }

    enum Depth: String, CaseIterable, Identifiable {
        case quick, balanced, deep
        var id: String { rawValue }
        var title: String {
            switch self {
            case .quick: return L("Quick")
            case .balanced: return L("Balanced")
            case .deep: return L("Deep")
            }
        }
        var effort: String {
            switch self {
            case .quick: return "low"
            case .balanced: return "medium"
            case .deep: return "high"
            }
        }
    }

    /// The key that sends a selection on demand. ⌃⌥G always works; a
    /// double-tap of one modifier can be added as a quicker alternative.
    /// What a click somewhere else does to the balloon that is open.
    enum ClickElsewhere: String, CaseIterable, Identifiable {
        case fade, bar, close
        var id: String { rawValue }

        var title: String {
            switch self {
            case .fade: return L("Fade the balloon")
            case .bar: return L("Shrink it to a bar")
            case .close: return L("Close the balloon")
            }
        }

        var hint: String {
            switch self {
            case .fade: return L("The balloon turns see-through, and clicks and scrolling pass to what is under it. Rest the pointer on it, or press ⌃⌥B, to bring it back.")
            case .bar: return L("The balloon shrinks to a see-through bar, and clicks and scrolling pass to what is under it. Rest the pointer on it, or press ⌃⌥B, to open it again.")
            case .close: return L("The balloon closes. ⌃⌥B opens it again.")
            }
        }
    }

    /// The modifier keys that, held with an arrow key, scroll the answer.
    enum ScrollKeys: String, CaseIterable, Identifiable {
        case controlOption, controlCommand, controlOptionShift, off
        var id: String { rawValue }

        var title: String {
            switch self {
            case .controlOption: return L("⌃⌥ and the arrow keys")
            case .controlCommand: return L("⌃⌘ and the arrow keys")
            case .controlOptionShift: return L("⌃⌥⇧ and the arrow keys")
            case .off: return L("Off")
            }
        }

        /// "⌃⌥", for sentences such as "⌃⌥↓ scrolls down".
        var label: String? {
            switch self {
            case .controlOption: return "⌃⌥"
            case .controlCommand: return "⌃⌘"
            case .controlOptionShift: return "⌃⌥⇧"
            case .off: return nil
            }
        }

        var carbonModifiers: Int? {
            switch self {
            case .controlOption: return controlKey | optionKey
            case .controlCommand: return controlKey | cmdKey
            case .controlOptionShift: return controlKey | optionKey | shiftKey
            case .off: return nil
            }
        }
    }

    enum SendKey: String, CaseIterable, Identifiable {
        case hotkey, doubleOption, doubleCommand, doubleControl
        var id: String { rawValue }

        var title: String {
            switch self {
            case .hotkey: return "⌃⌥G"
            case .doubleOption: return L("⌃⌥G or double-tap ⌥")
            case .doubleCommand: return L("⌃⌥G or double-tap ⌘")
            case .doubleControl: return L("⌃⌥G or double-tap ⌃")
            }
        }

        /// How to say it in a sentence: "press ⌃⌥G", "double-tap ⌥".
        var action: String {
            switch self {
            case .hotkey: return L("press ⌃⌥G")
            case .doubleOption: return L("double-tap ⌥")
            case .doubleCommand: return L("double-tap ⌘")
            case .doubleControl: return L("double-tap ⌃")
            }
        }

        var modifier: NSEvent.ModifierFlags? {
            switch self {
            case .hotkey: return nil
            case .doubleOption: return .option
            case .doubleCommand: return .command
            case .doubleControl: return .control
            }
        }
    }

    /// The smallest selection worth sending without being asked.
    enum MinimumSelection: String, CaseIterable, Identifiable {
        case anything, word, twoWords, fiveWords
        var id: String { rawValue }

        var title: String {
            switch self {
            case .anything: return L("Anything")
            case .word: return L("A whole word")
            case .twoWords: return L("2 words or more")
            case .fiveWords: return L("5 words or more")
            }
        }

        func allows(_ text: String) -> Bool {
            let letters = text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
            // Punctuation and spaces on their own are never worth sending.
            guard letters >= 2 else { return false }
            // Chinese, Japanese and Korean have no spaces: count characters there.
            let ideographs = text.unicodeScalars.filter { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) }.count
            let words = max(text.split(whereSeparator: { $0.isWhitespace }).count, ideographs)
            switch self {
            case .anything: return true
            case .word: return letters >= 3
            case .twoWords: return words >= 2
            case .fiveWords: return words >= 5
            }
        }
    }

    enum AppRule: String, CaseIterable, Identifiable {
        case allExcept, only
        var id: String { rawValue }
        var title: String { self == .allExcept ? L("Every app") : L("Only apps I choose") }
    }

    static let languages = GlossLanguages.all
    static let maxSelection = 40_000

    // MARK: Settings

    @Published var capturing: Bool { didSet { save(capturing, "capturing"); refreshWatchers(); broadcastState() } }
    @Published var mode: GlossMode { didSet { save(mode.rawValue, "mode"); broadcastState() } }
    @Published var motion: Bool { didSet { save(motion, "motion"); broadcastState() } }
    /// Whether the chosen way of answering can draw animations at all. Only Claude does, so with
    /// another provider every animation control steps aside and says why.
    var animationsAvailable: Bool { engineKind.provider.drawsAnimations }
    /// Animations are wanted and can be had. The setting itself is left alone while they cannot,
    /// so it is as the reader left it when they come back to Claude.
    var motionOn: Bool { motion && animationsAvailable }
    @Published var style: AnswerStyle { didSet { save(style.rawValue, "style"); broadcastState() } }
    @Published var replyLanguage: String { didSet { save(replyLanguage, "replyLanguage"); broadcastState() } }
    @Published var translateTo: String { didSet { save(translateTo, "translateTo"); broadcastState() } }

    @Published var engineKind: EngineKind {
        didSet {
            save(engineKind.rawValue, "engineKind")
            // Subscribers start on Sonnet 5.5 (about twice the answers from the same credits) unless they chose a model.
            broadcastState()
        }
    }
    @Published var modelID: String { didSet { save(modelID, "modelID"); broadcastState() } }
    /// The model used with the reader's own OpenAI key. Kept apart from the Claude choice, so switching
    /// "Answer with" back and forth returns to what was chosen for each.
    @Published var openAIModelID: String { didSet { save(openAIModelID, "openAIModelID"); broadcastState() } }
    @Published private(set) var hasOpenAIKey = false
    /// The model used on the reader's ChatGPT plan, from the list the plan offers. Empty until one is known.
    @Published var chatGPTModelID: String { didSet { save(chatGPTModelID, "chatGPTModelID"); broadcastState() } }
    let chatGPT = ChatGPTAccount()
    private var chatGPTWatch: AnyCancellable?
    /// The model the next answer will be asked of.
    var answerModelID: String {
        switch engineKind {
        case .openAIKey: return openAIModelID
        case .chatGPTPlan: return chatGPTModelID
        default: return modelID
        }
    }
    var answerModelName: String {
        switch engineKind {
        case .openAIKey: return OpenAICatalog.name(openAIModelID)
        case .chatGPTPlan:
            return chatGPT.models.first { $0.id == chatGPTModelID }?.name ?? chatGPTModelID
        default: return ModelCatalog.name(modelID)
        }
    }
    @Published var depth: Depth { didSet { save(depth.rawValue, "depth"); broadcastState() } }
    @Published var fastMode: Bool { didSet { save(fastMode, "fastMode") } }

    /// Tell Claude what related things were marked before, so a new answer can build on them.
    @Published var useMemory: Bool { didSet { save(useMemory, "useMemory"); broadcastState() } }
    /// True while older answers are being given topics.
    @Published private(set) var filingOlder = false
    @Published var filingNote: String?
    /// Open each answer in a balloon beside the selection, on this Mac. Off is
    /// companion mode: answers appear only on a linked iPhone or iPad.
    @Published var showOnMac: Bool {
        didSet {
            save(showOnMac, "showOnMac")
            if !showOnMac {
                balloons.closeAll()
                LibraryWindowController.shared.hide()
                TellPanel.shared.close()
                ModeHUD.shared.hide()
                dropPending(nil)
            }
            refreshWatchers()
            broadcastState()
        }
    }
    @Published var sendTrigger: SendTrigger {
        didSet {
            save(sendTrigger.rawValue, "sendTrigger")
            dropPending(nil)
            refreshWatchers()
            broadcastState()
        }
    }
    /// On: every selection starts a chat of its own. Off: selections continue
    /// one chat, so each answer can build on the last, until ⌃⌥N (or the
    /// companion) starts a new one.
    @Published var chatPerSelection: Bool {
        didSet {
            save(chatPerSelection, "chatPerSelection")
            currentChatID = nil
            registerNewChatKey()
            broadcastState()
        }
    }
    /// The chat that further selections join when they share one.
    private var currentChatID: UUID?
    /// A shared chat is closed at this many turns, so the conversation sent to Claude stays a sensible size.
    static let maxChatTurns = 15

    /// Arrow keys that scroll the answer on the companion and in the balloon.
    @Published var scrollKeys: ScrollKeys { didSet { save(scrollKeys.rawValue, "scrollKeys"); registerScrollKeys(); broadcastState() } }
    @Published var sendKey: SendKey { didSet { save(sendKey.rawValue, "sendKey"); watcher.doubleTapModifier = sendKey.modifier; broadcastState() } }
    @Published var clickElsewhere: ClickElsewhere { didSet { save(clickElsewhere.rawValue, "clickElsewhere"); balloons.clickElsewhereChanged() } }
    @Published var minimumSelection: MinimumSelection { didSet { save(minimumSelection.rawValue, "minimumSelection") } }
    /// Seconds to wait before a selection is sent. Typing or clicking in that time calls it off.
    @Published var settleDelay: Double { didSet { save(settleDelay, "settleDelay") } }
    @Published var skipEditable: Bool { didSet { save(skipEditable, "skipEditable") } }
    @Published var appRule: AppRule { didSet { save(appRule.rawValue, "appRule") } }
    @Published var includedApps: [String] { didSet { save(includedApps, "includedApps") } }
    @Published var clipboardFallback: Bool { didSet { save(clipboardFallback, "clipboardFallback") } }
    /// The reader's choice to leave the Mac's answer surfaces out of screen sharing,
    /// where macOS supports it. A plan includes it: see `captureHidingAllowed`.
    @Published var hideFromCapture: Bool {
        didSet {
            save(hideFromCapture, "hideFromCapture")
            applyHidingRule()
            refreshWatchers()
        }
    }
    @Published var sendCopies: Bool { didSet { save(sendCopies, "sendCopies"); refreshWatchers() } }
    /// Mac App Store edition: pressing ⌘C twice sends the selection.
    @Published var doubleCopy: Bool { didSet { save(doubleCopy, "doubleCopy"); refreshWatchers(); broadcastState() } }
    @Published var excludedApps: [String] { didSet { save(excludedApps, "excludedApps") } }

    // MARK: Runtime

    @Published private(set) var accessibilityGranted = false
    @Published private(set) var hasAPIKey = false
    @Published private(set) var pairingCode = ""
    @Published var launchAtLogin = false

    /// What the person has told Glossbeam, by typing to it, about what they
    /// are working on and how they want answers. Claude writes these down
    /// from typed messages only; marked text can never add one.
    @Published var standingNotes: [String] { didSet { save(standingNotes, "standingNotes"); broadcastState() } }

    /// A message typed on the Mac (⌃⌥T or the menu bar box): something to keep in mind, or a question.
    func tell(_ text: String) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        startCard(snippet: message, source: CardSource(appName: L("Typed"), bundleID: nil, kind: .typed), mode: .answer)
    }

    /// Applies what Claude noted from a typed message: drops first (the
    /// numbers refer to the list as Claude saw it), then additions.
    private func learn(remember: [String], forget: [String]) {
        guard !remember.isEmpty || !forget.isEmpty else { return }
        var updated = standingNotes
        if forget.contains("all") {
            updated = []
        } else {
            let dropped = Set(forget.compactMap { Int($0) }.map { $0 - 1 })
            updated = updated.enumerated().filter { !dropped.contains($0.offset) }.map(\.element)
        }
        for note in remember {
            let text = String(note.prefix(240))
            if !updated.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame }) { updated.append(text) }
        }
        updated = Array(updated.suffix(8))
        guard updated != standingNotes else { return }
        standingNotes = updated
        link.broadcast(.notice(updated.isEmpty ? L("Notes cleared") : L("Noted")))
        glossLog.info("told: \(updated.count, privacy: .public) note(s) kept")
    }

    func forgetNote(at index: Int) {
        guard standingNotes.indices.contains(index) else { return }
        standingNotes.remove(at: index)
    }

    /// The reader's own standing note, added to every request.
    @Published var ownInstructions: String { didSet { save(ownInstructions, "ownInstructions") } }
    /// Text size in the balloon and answer windows: 1 is the standard size.
    @Published var balloonTextScale: Double { didSet { save(balloonTextScale, "balloonTextScale") } }

    // MARK: Modes

    /// The built-in modes (as shipped, or as the person changed them), then their own.
    @Published private(set) var presets: [Preset] = Preset.builtIn {
        didSet {
            if let data = try? JSONEncoder().encode(presets) { defaults.set(data, forKey: "presets") }
            broadcastState()
        }
    }

    /// What the settings a mode covers are set to right now.
    var presetValues: Preset.Values {
        Preset.Values(balloon: showOnMac, menuBarIcon: showMenuBarIcon, sendTrigger: sendTrigger,
                      chatPerSelection: chatPerSelection, style: style, action: mode, depth: depth.rawValue,
                      motion: motion, memory: useMemory)
    }

    /// The mode the current settings add up to, if they match one.
    var currentPreset: Preset? {
        let values = presetValues
        return presets.first { $0.values == values }
    }

    /// Switches the mode and optionally shows its name when Mac answers are enabled.
    func apply(_ preset: Preset, announce: Bool = false) {
        let values = preset.values
        sendTrigger = values.sendTrigger
        chatPerSelection = values.chatPerSelection
        style = values.style
        mode = values.action
        depth = Depth(rawValue: values.depth) ?? .quick
        motion = values.motion
        useMemory = values.memory
        showOnMac = values.balloon
        showMenuBarIcon = values.menuBarIcon
        link.broadcast(.notice(L("Mode: \(preset.shownName)")))
        if announce && showOnMac { ModeHUD.shared.show(name: preset.shownName, symbol: preset.symbol, detail: values.summary) }
        glossLog.info("mode: \(preset.name, privacy: .private)")
    }

    /// ⌃⌥M: the mode after the current one, round and round. Only modes this Mac can use:
    /// without the companion plan the phone-only modes (Silent, Presenting) are skipped, or one
    /// press would hide the menu-bar icon and send answers to a phone that isn't there.
    func nextPreset() {
        let usable = presets.filter { $0.values.balloon || companionAllowed }
        guard !usable.isEmpty else { return }
        let index = currentPreset.flatMap { current in usable.firstIndex { $0.id == current.id } }
        apply(usable[((index ?? -1) + 1) % usable.count], announce: true)
    }

    func saveCurrentAsPreset(named raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        presets.append(Preset(id: UUID().uuidString, name: String(name.prefix(24)), symbol: "slider.horizontal.3",
                              blurb: "", values: presetValues))
    }

    /// Replaces what a mode sets with the settings as they are now.
    func updatePreset(_ id: String) {
        guard let index = presets.firstIndex(where: { $0.id == id }) else { return }
        presets[index].values = presetValues
    }

    func resetPreset(_ id: String) {
        guard let index = presets.firstIndex(where: { $0.id == id }), let original = presets[index].original else { return }
        presets[index] = original
    }

    func deletePreset(_ id: String) {
        presets.removeAll { $0.id == id && !$0.isBuiltIn }
    }

    /// The saved modes, with any built-in one that is missing put back in its place.
    private static func loadPresets(from defaults: UserDefaults) -> [Preset] {
        let saved = defaults.data(forKey: "presets").flatMap { try? JSONDecoder().decode([Preset].self, from: $0) } ?? []
        let builtIn = Preset.builtIn.map { original in saved.first { $0.id == original.id } ?? original }
        return builtIn + saved.filter { !$0.isBuiltIn }
    }
    /// Whether Glossbeam's icon sits in the menu bar. Hidden, everything keeps
    /// working; opening the app again brings up Settings.
    @Published var showMenuBarIcon: Bool { didSet { save(showMenuBarIcon, "showMenuBarIcon") } }

    let link = LinkServer()
    let store = CardStore()
    let balloons = BalloonController()
    let memory = MemoryIndex()

    private let defaults = UserDefaults.standard
    private let reader = SelectionReader()
    private let watcher = SelectionWatcher()
    private let clipboard = ClipboardWatcher()

    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var runOrder: [UUID] = []
    private var pendingDeltas: [UUID: (cardID: UUID, text: String)] = [:]
    private var flushTask: Task<Void, Never>?
    private var accessibilityTimer: Timer?
    private var observers: Set<AnyCancellable> = []

    /// What each app last reported as selected, so a selection that is merely
    /// still standing is not sent twice.
    private var lastSeen: [pid_t: String] = [:]
    private var lastClipboardCapture: (text: String, at: Date)?

    /// A selection that has been read but not sent yet: it is waiting out
    /// the delay, or waiting for a click on the Send button.
    private struct Pending {
        let id = UUID()
        var text: String
        var app: NSRunningApplication
        var route: String
        /// Where the selection is, for placing the balloon.
        var anchor: CGRect?
    }

    private var pending: Pending?
    private var settleTask: Task<Void, Never>?
    private let bubble = ConfirmBubble()

    private init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "capturing": false, "motion": true, "onSelection": true, "clipboardFallback": true, "showOnMac": true, "useMemory": true, "showMenuBarIcon": true, "chatPerSelection": true,
            "sendCopies": false, "fastMode": false,
            "replyLanguage": AppLanguage.defaultReplyLanguage, "translateTo": AppLanguage.defaultReplyLanguage,
            "excludedApps": ["com.1password.1password", "com.agilebits.onepassword7", "com.apple.keychainaccess",
                             "com.apple.Passwords", "com.bitwarden.desktop", "com.lastpass.LastPass"],
        ])
        capturing = d.bool(forKey: "capturing")
        mode = GlossMode(rawValue: d.string(forKey: "mode") ?? "") ?? .auto
        motion = d.bool(forKey: "motion")
        style = AnswerStyle(rawValue: d.string(forKey: "style") ?? "") ?? .standard
        replyLanguage = d.string(forKey: "replyLanguage") ?? "English"
        translateTo = d.string(forKey: "translateTo") ?? AppLanguage.defaultReplyLanguage
        let storedModel = d.string(forKey: "modelID") ?? ModelCatalog.defaultID
        modelID = ModelCatalog.isOffered(storedModel) ? storedModel : ModelCatalog.defaultID
        let storedOpenAIModel = d.string(forKey: "openAIModelID") ?? OpenAICatalog.defaultID
        openAIModelID = OpenAICatalog.isOffered(storedOpenAIModel) ? storedOpenAIModel : OpenAICatalog.defaultID
        chatGPTModelID = d.string(forKey: "chatGPTModelID") ?? ""
        depth = Depth(rawValue: d.string(forKey: "depth") ?? "") ?? .quick
        fastMode = d.bool(forKey: "fastMode")
        showOnMac = d.bool(forKey: "showOnMac")
        useMemory = d.bool(forKey: "useMemory")
        if let stored = d.string(forKey: "sendTrigger"), let trigger = SendTrigger(rawValue: stored) {
            sendTrigger = trigger
        } else {
            // Before this setting existed there was one switch: every selection, or the key only.
            sendTrigger = d.bool(forKey: "onSelection") ? .immediately : .key
        }
        sendKey = SendKey(rawValue: d.string(forKey: "sendKey") ?? "") ?? .hotkey
        scrollKeys = ScrollKeys(rawValue: d.string(forKey: "scrollKeys") ?? "") ?? .controlOption
        clickElsewhere = ClickElsewhere(rawValue: d.string(forKey: "clickElsewhere") ?? "") ?? .fade
        showMenuBarIcon = d.bool(forKey: "showMenuBarIcon")
        chatPerSelection = d.bool(forKey: "chatPerSelection")
        ownInstructions = d.string(forKey: "ownInstructions") ?? ""
        standingNotes = d.stringArray(forKey: "standingNotes") ?? []
        balloonTextScale = d.object(forKey: "balloonTextScale") as? Double ?? 1
        presets = Self.loadPresets(from: d)
        minimumSelection = MinimumSelection(rawValue: d.string(forKey: "minimumSelection") ?? "") ?? .anything
        settleDelay = d.double(forKey: "settleDelay")
        skipEditable = d.bool(forKey: "skipEditable")
        appRule = AppRule(rawValue: d.string(forKey: "appRule") ?? "") ?? .allExcept
        includedApps = d.stringArray(forKey: "includedApps") ?? []
        clipboardFallback = d.bool(forKey: "clipboardFallback")
        hideFromCapture = d.bool(forKey: "hideFromCapture")
        sendCopies = d.bool(forKey: "sendCopies")
        doubleCopy = d.object(forKey: "doubleCopy") as? Bool ?? true
        excludedApps = d.stringArray(forKey: "excludedApps") ?? []

        let key = Keychain.get("anthropic-api-key")
        if let stored = d.string(forKey: "engineKind"), let kind = EngineKind(rawValue: stored),
           EngineKind.available.contains(kind) {
            engineKind = kind
        } else if key != nil {
            engineKind = .apiKey
        } else {
            // A new Mac with no key starts on the plan where the plan exists: its first screen offers the trial.
            engineKind = EngineKind.available.first ?? .apiKey
        }
        // A Mac that never touched the switch is switched on once, the first time it can answer
        // (switchOnOnceReady). One that did keeps its choice.
        // (Only what was saved or passed counts: object(forKey:) would also find the registered default.)
        let touched = d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["capturing"] != nil
            || d.volatileDomain(forName: UserDefaults.argumentDomain)["capturing"] != nil
        if touched { d.set(true, forKey: "firstSwitchOnDone") }
        hasAPIKey = key != nil
        hasOpenAIKey = Keychain.get("openai-api-key") != nil
        chatGPT.load()
        // The sign-in and its model list live in their own object; what depends on them here follows it.
        chatGPTWatch = chatGPT.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.settleChatGPTModel()
                self.objectWillChange.send()
                self.broadcastState()
                self.switchOnOnceReady()
            }
        }
        settleChatGPTModel()
    }

    /// Keeps the chosen model to one the plan offers: the reader's choice while it is still listed, else the first.
    private func settleChatGPTModel() {
        guard let first = chatGPT.models.first else { return }
        if !chatGPT.models.contains(where: { $0.id == chatGPTModelID }) { chatGPTModelID = first.id }
    }

    private func save(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
    }

    // MARK: - Startup

    func start() {
        store.load()
        launchAtLogin = LaunchAtLogin.isEnabled
        accessibilityGranted = Accessibility.isGranted

        #if DEBUG
        if let forced = defaults.string(forKey: "debugPairCode"), GlossLink.isValid(forced) {
            pairingCode = GlossLink.normalize(forced)
        }
        #endif
        if pairingCode.isEmpty {
            if let stored = Keychain.get("pairing-code"), GlossLink.isValid(stored) {
                pairingCode = stored
            } else {
                pairingCode = GlossLink.newPairingCode()
                Keychain.set(pairingCode, for: "pairing-code")
            }
        }

        // The memory follows the history: rebuilt shortly after cards change.
        memory.rebuild(from: store.cards)
        store.$cards
            .debounce(for: .seconds(0.6), scheduler: RunLoop.main)
            .sink { [weak self] cards in self?.memory.rebuild(from: cards) }
            .store(in: &observers)


        link.onHello = { [weak self] peer in self?.greet(peer) }
        link.onMessage = { [weak self] peer, message in self?.handle(message, from: peer) }
        syncCompanionLink()

        watcher.onTrigger = { [weak self] trigger in self?.selectionMayHaveChanged(trigger) }
        watcher.onActivity = { [weak self] activity in self?.userWasActive(activity) }
        watcher.onDoubleTap = { [weak self] in self?.sendSelectionNow() }
        watcher.doubleTapModifier = sendKey.modifier
        bubble.onExpire = { [weak self] in self?.dropPending("the Send button was not clicked") }
        clipboard.isOwnChange = { [reader] count in reader.isOwnClipboardChange(count) }
        clipboard.onCopy = { [weak self] text in self?.copied(text) }

        // ⌃⌥G sends the current selection; ⌃⌥⇧G switches capturing on and off.
        HotKeys.shared.register(id: 1, keyCode: kVK_ANSI_G, modifiers: controlKey | optionKey) { [weak self] in
            self?.sendSelectionNow()
        }
        HotKeys.shared.register(id: 2, keyCode: kVK_ANSI_G, modifiers: controlKey | optionKey | shiftKey) { [weak self] in
            self?.capturing.toggle()
        }
        registerScrollKeys()
        registerNewChatKey()
        registerShowKey()
        // ⌃⌥T opens a box for typing to Glossbeam.
        HotKeys.shared.register(id: 5, keyCode: kVK_ANSI_T, modifiers: controlKey | optionKey) { [weak self] in
            // Paused: what is typed would go nowhere, so the box does not open.
            guard let self, !self.answersPaused else { return }
            TellPanel.shared.toggle()
        }
        // ⌃⌥M steps through the modes.
        HotKeys.shared.register(id: 4, keyCode: kVK_ANSI_M, modifiers: controlKey | optionKey) { [weak self] in
            self?.nextPreset()
        }

        if CaptureRoute.readsSelections {
            accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkAccessibility() }
            }
        }
        refreshWatchers()
        glossLog.info("started: accessibility \(self.accessibilityGranted, privacy: .public), capturing \(self.capturing, privacy: .public), answers from \(self.currentState.engineLabel, privacy: .public)")
        glossLog.info("language: \(Bundle.main.preferredLocalizations.first ?? "?", privacy: .public), right to left: \(MacLayout.direction == .rightToLeft, privacy: .public)")

        // Any app on this Mac can post these notifications, so only builds that never leave it listen:
        // not the open edition, which people build themselves from source.
    }

    var macName: String {
        #if DEBUG
        if let requested = defaults.string(forKey: "debugMacName") { return requested }
        #endif
        return Host.current().localizedName ?? "Mac"
    }

    var invite: PairingInvite {
        return PairingInvite(code: pairingCode, macName: macName, host: LocalAddress.current(),
                      port: link.port == 0 ? nil : link.port)
    }

    /// Makes a fresh code. Phones paired with the old one stop working.
    func resetPairing() {
        pairingCode = GlossLink.newPairingCode()
        Keychain.set(pairingCode, for: "pairing-code")
        linkRunning = false
        syncCompanionLink()
    }

    // MARK: - The companion is part of the Mac + Companion plan

    /// Whether this Mac may link an iPhone or iPad. In the public app that is the
    /// Mac + Companion plan; your own build always may.
    var companionAllowed: Bool {
        return false                                  // the open edition has no companion
    }

    /// Where an answer opens: what the reader chose under "Show answers", and
    /// nothing else. The plan never overrides it.
    var answersOnMac: Bool { showOnMac }

    /// A phone-only selection can still be confirmed with the send key, without
    /// drawing a Send button on the shared Mac or automatically sending the text.
    var effectiveSendTrigger: SendTrigger {
        !showOnMac && sendTrigger == .confirm ? .key : sendTrigger
    }

    /// The reader chose an iPhone or iPad, but this Mac may not link one: it never
    /// had the plan, or the plan ended. Nothing is read, sent or shown until they
    /// choose again, so a plan that lapses cannot open a balloon on a shared screen.
    var pausedForCompanion: Bool { !showOnMac && !companionAllowed }

    // MARK: - Leaving answers out of screen sharing is part of two plans

    /// Whether this Mac may leave its answers out of screen sharing. In the public
    /// app that is the Mac + Hidden or the Mac + Companion plan; your own build always may.
    var captureHidingAllowed: Bool {
        // Your own build always may, and so may the open edition, where everything is included.
        return true
    }

    /// Whether answers are being left out of screen sharing now: the reader asked
    /// for it and the plan includes it.
    var hidesFromCapture: Bool { hideFromCapture && captureHidingAllowed }

    /// The reader asked for answers to stay out of screen sharing, but this Mac's
    /// plan does not include that: it never did, or it ended. Answers are not
    /// shown in the open instead. Nothing is read, sent or shown until the reader
    /// chooses again, so a plan that lapses cannot put a balloon in a screen share.
    var pausedForHiding: Bool { showOnMac && hideFromCapture && !captureHidingAllowed }

    /// Answers are held back for either reason. Each has its own sentence in
    /// Settings and in the menu; the rest of the app only needs to know to stop.
    var answersPaused: Bool { pausedForCompanion || pausedForHiding }

    /// Whether a balloon or a reading window may open on this Mac now: answers are
    /// shown here, and they are not being held back to keep them out of a share.
    var mayOpenAnswerWindows: Bool { showOnMac && !pausedForHiding }

    /// Brings the answer surfaces in line with the setting and the plan. A window
    /// is left out of capture whenever the reader asked for that, with or without
    /// the plan: a plan that ends pauses answers and closes the ones that are
    /// open. It never turns a hidden window into one a screen share can see.
    private func applyHidingRule() {
        if pausedForHiding {
            balloons.closeAll()
            TellPanel.shared.close()
            ModeHUD.shared.hide()
            dropPending(nil)
        }
        CapturePrivacy.refresh(hidden: hideFromCapture)
    }

    /// A phone-only mode that requires the send key must also stop automatic clipboard reads.
    var automaticCopiesAvailable: Bool { !answersPaused && (showOnMac || effectiveSendTrigger != .key) }

    /// Pressing an app's Copy is something that app can notice, and so can a web
    /// page inside it. While answers are kept off this Mac (Silent, Presenting, or
    /// a mode of the reader's own) Glossbeam never does it, for a selection or for
    /// the send key: an app that hides its selection is then not read at all.
    var mayPressCopy: Bool { showOnMac }

    private var linkRunning = false

    /// Listens for the companion only while the plan includes it. A Mac without it
    /// does not announce itself on the network and accepts no device. Called
    /// whenever the account changes, so the other thing a plan decides, leaving
    /// answers out of screen sharing, is brought in line here too.
    func syncCompanionLink() {
        let allowed = companionAllowed
        if allowed, !linkRunning {
            link.start(code: pairingCode, serviceName: macName)
            linkRunning = true
        } else if !allowed, linkRunning {
            link.stop()
            linkRunning = false
        }
        applyHidingRule()
        refreshWatchers()
        objectWillChange.send()
    }

    func setAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(trimmed.isEmpty ? nil : trimmed, for: "anthropic-api-key")
        hasAPIKey = !trimmed.isEmpty
        if hasAPIKey { engineKind = .apiKey }
        broadcastState()
        switchOnOnceReady()
    }

    func setOpenAIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(trimmed.isEmpty ? nil : trimmed, for: "openai-api-key")
        hasOpenAIKey = !trimmed.isEmpty
        if hasOpenAIKey { engineKind = .openAIKey }
        broadcastState()
        switchOnOnceReady()
    }


    /// A new Mac starts switched off. The first time it has a way to answer (a trial or a plan,
    /// a saved key, a ChatGPT sign-in) it switches itself on once and says so, so the first
    /// selection works. After that the switch is the person's.
    func switchOnOnceReady() {
        guard !defaults.bool(forKey: "firstSwitchOnDone"), engineProblem == nil else { return }
        defaults.set(true, forKey: "firstSwitchOnDone")
        guard !capturing else { return }
        capturing = true
        ModeHUD.shared.show(name: L("Glossbeam is on"), symbol: "checkmark.circle", detail: L("Select text in any app."))
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLogin.set(enabled)
        } catch {
            NSLog("Glossbeam: launch at login failed: \(error.localizedDescription)")
        }
        launchAtLogin = LaunchAtLogin.isEnabled
    }

    // MARK: - Permissions and watchers

    private func checkAccessibility() {
        let granted = Accessibility.isGranted
        guard granted != accessibilityGranted else { return }
        accessibilityGranted = granted
        glossLog.info("accessibility access is now \(granted ? "granted" : "missing", privacy: .public)")
        refreshWatchers()
        broadcastState()
    }

    private func refreshWatchers() {
        let watchInput = capturing && accessibilityGranted && !answersPaused
        let copyTwice = false
        if watchInput != watcher.isRunning {
            watchInput ? watcher.start() : watcher.stop()
        }
        if !watchInput { dropPending(nil) }
        let everyCopy = capturing && sendCopies && automaticCopiesAvailable
        clipboard.wantsEveryCopy = everyCopy
        if everyCopy || copyTwice {
            clipboard.start(quick: copyTwice)
        } else if clipboard.isRunning {
            clipboard.stop()
        }
    }

    /// Nothing can answer yet: no plan signed in and no key. The menu then offers the two ways in.
    var needsSetup: Bool {
        return false                                  // no plan to start: the key and ChatGPT settings say what is missing
    }

    /// The modes to offer. One that sends answers to a phone is listed only where a phone can be linked, or while it is in use.
    var shownPresets: [Preset] {
        presets.filter { $0.values.balloon || companionAllowed || $0.id == currentPreset?.id }
    }

    var engineProblem: String? {
        switch engineKind {
        case .apiKey:
            return hasAPIKey ? nil : L("Add an Anthropic API key in Glossbeam settings.")
        case .openAIKey:
            return hasOpenAIKey ? nil : L("Add an OpenAI API key in Glossbeam settings.")
        case .chatGPTPlan:
            return chatGPT.isSignedIn ? nil : L("Sign in to ChatGPT in Glossbeam settings.")
        }
    }

    private var statusProblem: String? {
        if let engineProblem { return engineProblem }
        if CaptureRoute.readsSelections, !accessibilityGranted {
            return L("Glossbeam on your Mac needs Accessibility access before it can read selections.")
        }
        return nil
    }

    /// How a selection is sent with a key, as the end of "Select, then …".
    var sendAction: String {
        return sendKey.action
    }

    /// What the companion is told about sending. The Mac App Store edition is
    /// always asked; it never sends a selection by itself.
    private var announcedTrigger: SendTrigger {
        return effectiveSendTrigger
    }

    private var currentState: MacState {
        var state = MacState(capturing: capturing, mode: mode, motion: motionOn, translateTo: translateTo,
                 replyLanguage: replyLanguage, style: style, trigger: announcedTrigger, sendKeyLabel: sendAction,
                 engineLabel: "\(engineKind.label) · \(answerModelName)",
                 problem: statusProblem, balloon: showOnMac, scrollKeysLabel: scrollKeys.label,
                 chatPerSelection: chatPerSelection, newChatKey: chatPerSelection ? nil : "⌃⌥N",
                 presets: presets.map { PresetBrief(id: $0.id, name: $0.shownName, blurb: $0.shownBlurb) },
                 presetID: currentPreset?.id, notes: standingNotes)
        state.animations = animationsAvailable
        state.provider = engineKind.provider.rawValue
        return state
    }

    /// ↓ and ↑ scroll the answer, ← and → move between answers, each with the chosen modifiers.
    private func registerScrollKeys() {
        HotKeys.shared.unregister([10, 11, 12, 13])
        guard let modifiers = scrollKeys.carbonModifiers else { return }
        let keys: [(UInt32, Int, Nudge, Bool)] = [
            (10, kVK_DownArrow, .down, true), (11, kVK_UpArrow, .up, true),
            (12, kVK_RightArrow, .next, false), (13, kVK_LeftArrow, .previous, false),
        ]
        for (id, keyCode, nudge, repeats) in keys {
            HotKeys.shared.register(id: id, keyCode: keyCode, modifiers: modifiers, repeats: repeats) { [weak self] in
                self?.nudge(nudge)
            }
        }
    }

    /// ⌃⌥B brings a stepped-back balloon forward, steps an open one back, or reopens the last one.
    private func registerShowKey() {
        HotKeys.shared.register(id: 6, keyCode: kVK_ANSI_B, modifiers: controlKey | optionKey) { [weak self] in
            self?.balloons.toggleCurrent()
        }
    }

    /// ⌃⌥N, only while selections share one chat.
    private func registerNewChatKey() {
        HotKeys.shared.unregister([3])
        guard !chatPerSelection else { return }
        HotKeys.shared.register(id: 3, keyCode: kVK_ANSI_N, modifiers: controlKey | optionKey) { [weak self] in
            self?.newChat()
        }
    }

    /// Ends the chat in progress: the next selection starts a new one.
    func newChat() {
        guard !chatPerSelection else { return }
        currentChatID = nil
        balloons.dismissCurrent()
        link.broadcast(.notice(L("New chat. Your next selection starts it.")))
        glossLog.info("new chat asked for")
    }

    /// Moves the answer wherever it is showing: on linked companions, and in the balloon on this Mac.
    func nudge(_ nudge: Nudge) {
        link.broadcast(.nudge(nudge))
        balloons.scroll(nudge)
    }

    private func broadcastState() {
        link.broadcast(.state(currentState))
    }

    // MARK: - Selections

    private func selectionMayHaveChanged(_ trigger: SelectionWatcher.Trigger) {
        // A new press anywhere means whatever was waiting is no longer wanted.
        // (Clicks on the Send button itself never arrive here.)
        if trigger.kind == .press {
            dropPending("you clicked somewhere else")
            // A click outside a balloon makes it step back (or closes it), unless it was pinned or expanded.
            balloons.clickedElsewhere()
        }

        // With "Only with the key" nothing is read until the key is pressed.
        guard capturing, !answersPaused, accessibilityGranted, effectiveSendTrigger != .key,
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        guard mayReadUnasked(app.bundleIdentifier) else { return }

        // A plain click only tells us whether the old selection is gone, so it
        // never goes near the clipboard.
        let allowClipboard = trigger.isSelectionGesture && clipboardFallback && mayPressCopy && trigger.textCursor != false
        let options = SelectionReader.Options(allowClipboard: allowClipboard, point: Self.pointerPosition(),
                                              bundleID: app.bundleIdentifier)
        let pid = app.processIdentifier
        reader.read(pid: pid, options: options) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .text(let selection):
                let text = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let viaClipboard = selection.viaClipboard
                let editable = selection.editable
                switch trigger.kind {
                case .press:
                    // Still the same text while the button is down means the
                    // drag is about something else (a scroll bar, a window).
                    // Anything different means the old selection is gone.
                    if self.lastSeen[pid] != text { self.lastSeen[pid] = nil }
                    return
                case .click:
                    self.lastSeen[pid] = text
                    return
                case .gesture:
                    break
                }
                if viaClipboard {
                    if let last = self.lastClipboardCapture, last.text == text, Date().timeIntervalSince(last.at) < 2 { return }
                    self.lastClipboardCapture = (text, Date())
                } else {
                    if self.lastSeen[pid] == text {
                        glossLog.info("gesture in \(app.localizedName ?? "?", privacy: .private): the earlier selection is still standing, not sent again")
                        return
                    }
                    self.lastSeen[pid] = text
                }
                if let reason = self.rejection(of: text, editable: editable) {
                    glossLog.info("selection in \(app.localizedName ?? "?", privacy: .private) not sent: \(reason, privacy: .public)")
                    return
                }
                self.offer(text, app: app, route: viaClipboard ? "clipboard" : "accessibility",
                           anchor: Self.screenRect(selection.bounds))
            case .empty, .unknown:
                self.lastSeen[pid] = nil
                if trigger.isSelectionGesture, let copied = self.copiedDuringGesture(since: trigger.clipboardAtPress) {
                    // The app drew its own selection and copied it when the button came up.
                    if let last = self.lastClipboardCapture, last.text == copied, Date().timeIntervalSince(last.at) < 2 { return }
                    self.lastClipboardCapture = (copied, Date())
                    if let reason = self.rejection(of: copied, editable: false) {
                        glossLog.info("selection in \(app.localizedName ?? "?", privacy: .private) not sent: \(reason, privacy: .public)")
                        return
                    }
                    self.offer(copied, app: app, route: "copied by the app", anchor: nil)
                    return
                }
                if trigger.isSelectionGesture {
                    let cursor = trigger.textCursor.map { $0 ? "text" : "not text" } ?? "unknown"
                    glossLog.info("selection gesture in \(app.localizedName ?? "?", privacy: .private): nothing readable (pointer \(cursor, privacy: .public), clipboard route \(allowClipboard ? "tried" : "skipped", privacy: .public))")
                }
            case .secure:
                glossLog.info("selection gesture in a password field: not read")
            }
        }
    }

    /// Text an app put on the clipboard by itself while the mouse was being
    /// dragged. Programs running inside a terminal (Claude Code, tmux, vim)
    /// draw their own selection, so the Mac sees none, but many of them copy
    /// it on release.
    private func copiedDuringGesture(since changeCount: Int) -> String? {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != changeCount, !reader.isOwnClipboardChange(pasteboard.changeCount) else { return nil }
        guard !pasteboard.glossContainsPrivateContent, let text = pasteboard.string(forType: .string) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Why a selection should not be sent without being asked, if there is a reason.
    private func rejection(of text: String, editable: Bool) -> String? {
        if !minimumSelection.allows(text) {
            return minimumSelection == .anything
                ? "nothing but punctuation or spaces"
                : "shorter than your minimum (\(minimumSelection.title.lowercased()))"
        }
        if skipEditable, editable {
            return "it is in a text box or editor, which you chose to skip"
        }
        return nil
    }

    /// A fresh selection that passed the filters: send it now, after the
    /// delay, or once it is confirmed, depending on the setting.
    private func offer(_ text: String, app: NSRunningApplication, route: String, anchor: CGRect?) {
        dropPending(nil)
        // Without a rectangle from the app, the pointer at the end of the gesture marks the spot.
        let pointer = NSEvent.mouseLocation
        let anchor = anchor ?? CGRect(x: pointer.x, y: pointer.y - 6, width: 1, height: 12)
        switch effectiveSendTrigger {
        case .key:
            break
        case .immediately:
            guard settleDelay > 0 else {
                capture(text, app: app, kind: .selection, route: route, anchor: anchor)
                return
            }
            let waiting = Pending(text: text, app: app, route: route, anchor: anchor)
            pending = waiting
            let delay = settleDelay
            settleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.pending?.id == waiting.id else { return }
                self.pending = nil
                self.capture(waiting.text, app: waiting.app, kind: .selection, route: waiting.route, anchor: waiting.anchor)
            }
        case .confirm:
            pending = Pending(text: text, app: app, route: route, anchor: anchor)
            bubble.show(near: NSEvent.mouseLocation) { [weak self] in
                guard let self, let confirmed = self.pending else { return }
                self.pending = nil
                self.capture(confirmed.text, app: confirmed.app, kind: .selection,
                             route: confirmed.route + ", confirmed", anchor: confirmed.anchor)
            }
        }
    }

    /// Forget a selection that was waiting to be sent.
    private func dropPending(_ reason: String?) {
        guard pending != nil || bubble.isShowing else { return }
        pending = nil
        settleTask?.cancel()
        settleTask = nil
        bubble.hide()
        if let reason {
            glossLog.info("selection not sent: \(reason, privacy: .public)")
        }
    }

    private func userWasActive(_ activity: SelectionWatcher.Activity) {
        switch activity {
        case .key(let code):
            if code == 53 { balloons.dismissCurrent() } // Esc
            dropPending("you started typing")
        case .scroll:
            // The button would be left behind by the text it belongs to.
            if sendTrigger == .confirm { dropPending("you scrolled away") }
        }
    }

    /// Apps Glossbeam may read on its own. The send key is held only to the
    /// "never read in" list, because pressing it is asking.
    private func mayReadUnasked(_ bundleID: String?) -> Bool {
        guard let bundleID else { return appRule == .allExcept }
        if excludedApps.contains(bundleID) { return false }
        return appRule == .allExcept || includedApps.contains(bundleID)
    }

    /// Turns a rectangle from the Accessibility API (measured down from the
    /// top of the main display) into AppKit's (measured up from its bottom).
    private static func screenRect(_ accessibility: CGRect?) -> CGRect? {
        guard let accessibility, let primary = NSScreen.screens.first else { return nil }
        return CGRect(x: accessibility.minX, y: primary.frame.height - accessibility.maxY,
                      width: accessibility.width, height: accessibility.height)
    }

    /// The pointer in the top-left-origin coordinates the Accessibility API uses.
    private static func pointerPosition() -> CGPoint? {
        guard let primary = NSScreen.screens.first else { return nil }
        let location = NSEvent.mouseLocation
        return CGPoint(x: location.x, y: primary.frame.height - location.y)
    }

    /// The send key: send whatever is selected right now. ⌃⌥G works even
    /// when capturing is off; nothing is filtered, because pressing it is asking.
    func sendSelectionNow() {
        // Paused delivery must not read the selection or request permission.
        guard !answersPaused else { return }
        readSelectionNow()
    }

    /// Text the reader handed over on purpose: the Services menu, ⌘C twice, or
    /// the send key with something copied. Nothing is filtered, because doing
    /// any of them is asking; only the "never read in" list still applies.
    func explain(handed raw: String, by route: String) {
        guard !answersPaused else { return }
        dropPending(nil)
        let app = NSWorkspace.shared.frontmostApplication
        if let bundleID = app?.bundleIdentifier, excludedApps.contains(bundleID) { return }
        let pointer = NSEvent.mouseLocation
        capture(raw.trimmingCharacters(in: .whitespacesAndNewlines), app: app, kind: .hotkey, route: route,
                anchor: CGRect(x: pointer.x, y: pointer.y - 6, width: 1, height: 12))
    }

    private func readSelectionNow() {
        guard accessibilityGranted else {
            Accessibility.request()
            return
        }
        dropPending(nil)
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        if let bundleID = app.bundleIdentifier, excludedApps.contains(bundleID) { return }
        let options = SelectionReader.Options(allowClipboard: mayPressCopy, point: nil, bundleID: app.bundleIdentifier)
        let pid = app.processIdentifier
        reader.read(pid: pid, options: options) { [weak self] outcome in
            guard let self, case .text(let selection) = outcome else { return }
            let text = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.lastSeen[pid] = text
            self.capture(text, app: app, kind: .hotkey, route: selection.viaClipboard ? "clipboard" : "accessibility",
                         anchor: Self.screenRect(selection.bounds))
        }
    }

    private func copied(_ raw: String) {
        guard capturing, sendCopies, automaticCopiesAvailable else { return }
        let app = NSWorkspace.shared.frontmostApplication
        if let bundleID = app?.bundleIdentifier, excludedApps.contains(bundleID) { return }
        capture(raw.trimmingCharacters(in: .whitespacesAndNewlines), app: app, kind: .clipboard)
    }

    private func capture(_ text: String, app: NSRunningApplication?, kind: CardSource.Kind, route: String = "copy",
                         anchor: CGRect? = nil) {
        guard text.count >= 2 else { return }
        let source = CardSource(appName: app?.localizedName ?? "Mac", bundleID: app?.bundleIdentifier, kind: kind)
        glossLog.info("capture from \(source.appName, privacy: .private) via \(kind.rawValue, privacy: .public), read through \(route, privacy: .public): \(text.count, privacy: .public) characters, \(self.link.peers.count, privacy: .public) companion(s) linked")
        startCard(snippet: text, source: source, mode: mode, anchor: anchor)
    }

    // MARK: - Cards and turns

    private func startCard(snippet: String, source: CardSource, mode: GlossMode, forceMotion: Bool = false,
                           anchor: CGRect? = nil) {
        let forceMotion = forceMotion && animationsAvailable
        // Paused: there is nowhere the reader allowed an answer to appear.
        guard !answersPaused else { return }
        // Answers to questions typed on the companion stay on the companion.
        let showBalloon = answersOnMac && source.kind != .phone
        // One chat for many selections: this one joins the chat in progress.
        if !chatPerSelection, !source.isTyped, snippet.count <= Self.maxSelection,
           let chatID = currentChatID, let chat = store.card(chatID), chat.turns.count < Self.maxChatTurns {
            let turn = Turn(question: snippet, mode: mode, motion: motionOn || forceMotion, animate: forceMotion ? true : nil,
                            marked: true, markedIn: source.appName)
            store.update(chatID) { $0.turns.append(turn) }
            link.broadcast(.turn(cardID: chatID, turn: turn))
            if showBalloon { balloons.show(cardID: chatID, anchor: anchor, fromTurn: turn.id) }
            run(cardID: chatID, turnID: turn.id, forceMotion: forceMotion)
            return
        }
        var turn = Turn(question: nil, mode: mode, motion: motionOn || forceMotion, animate: forceMotion ? true : nil)
        if snippet.count > Self.maxSelection {
            // Sending a cut-off selection would explain the wrong thing, so say so instead.
            turn.state = .failed
            turn.error = L("That selection is \(snippet.count.formatted()) characters long. Glossbeam handles up to \(Self.maxSelection.formatted()); select a smaller part.")
            turn.finishedAt = Date()
            let card = Card(snippet: String(snippet.prefix(600)) + "…", source: source, turns: [turn])
            store.add(card)
            link.broadcast(.card(card))
            if showBalloon { balloons.show(cardID: card.id, anchor: anchor) }
            return
        }
        let card = Card(snippet: snippet, source: source, turns: [turn])
        store.add(card)
        link.broadcast(.card(card))
        if !source.isTyped { currentChatID = card.id }
        if showBalloon { balloons.show(cardID: card.id, anchor: anchor) }
        run(cardID: card.id, turnID: turn.id, forceMotion: forceMotion)
    }

    private func addTurn(to cardID: UUID, question: String?, mode: GlossMode, motion: Bool, forceMotion: Bool) {
        // Paused: an answer that is still open takes no follow-up either.
        guard !answersPaused, store.card(cardID) != nil else { return }
        let turn = Turn(question: question, mode: mode, motion: motion, animate: forceMotion ? true : nil)
        store.update(cardID) { $0.turns.append(turn) }
        link.broadcast(.turn(cardID: cardID, turn: turn))
        run(cardID: cardID, turnID: turn.id, forceMotion: forceMotion)
    }

    private func makeEngine() -> AnswerEngine? {
        switch engineKind {
        case .apiKey:
            guard let key = Keychain.get("anthropic-api-key") else { return nil }
            return AnthropicEngine(apiKey: key)
        case .openAIKey:
            guard let key = Keychain.get("openai-api-key") else { return nil }
            return OpenAIEngine(apiKey: key)
        case .chatGPTPlan:
            guard chatGPT.isSignedIn, !chatGPTModelID.isEmpty else { return nil }
            let account = chatGPT
            return OpenAIEngine(credential: { try await account.token() })
        }
    }

    private func run(cardID: UUID, turnID: UUID, forceMotion: Bool) {
        guard let card = store.card(cardID), let index = card.turnIndex(turnID) else { return }
        guard let engine = makeEngine() else {
            finish(cardID, turnID, state: .failed, error: engineProblem ?? L("No answer engine is set up."))
            return
        }
        let turn = card.turns[index]
        // A burst of selections should not pile up requests: beyond three in
        // flight, the oldest is stopped.
        runOrder.removeAll { tasks[$0] == nil }
        if runOrder.count >= 3, let oldest = runOrder.first {
            tasks[oldest]?.cancel()
        }
        runOrder.append(turnID)
        let preferences = Prompts.Preferences(replyLanguage: replyLanguage, translateTo: translateTo, note: ownInstructions)
        let motion: Prompts.Motion = forceMotion ? .promised : (turn.motion ? .offered : .off)
        let model = answerModelID, effort = depth.effort, fast = fastMode

        // What was marked before that this selection relates to: one line each.
        var notes: [String] = []
        // Whether the latest message is the person's own typed words: a question typed
        // on the companion or the Mac, or a follow-up. Passes over a selection are not.
        let typed = turn.marked != true && (turn.question != nil || (index == 0 && card.source.isTyped))
        // The text this turn is about: the card's own, or what was marked later in a shared chat.
        let subject = turn.marked == true ? (turn.question ?? card.snippet) : card.snippet
        if useMemory, index == 0 || turn.marked == true, !card.source.isTyped {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            let own = MemoryIndex.normalized(subject)
            for connection in memory.recall(text: subject, in: store.cards, excluding: card.id, limit: 5) {
                let earlier = connection.card
                // The same text marked again is not a connection worth telling Claude about.
                guard MemoryIndex.normalized(earlier.snippet) != own, notes.count < 3 else { continue }
                let when = formatter.localizedString(for: earlier.createdAt, relativeTo: Date())
                let marked = earlier.snippet.replacingOccurrences(of: "\n", with: " ")
                notes.append("- \(when), in \(earlier.source.appName): \"\(marked.prefix(120))\". \(MemoryIndex.gist(of: earlier))")
            }
            if !notes.isEmpty {
                glossLog.info("memory: \(notes.count, privacy: .public) earlier card(s) passed along with this selection")
            }
        }
        let request = EngineRequest(
            system: Prompts.system(mode: turn.mode, style: style, motion: motion, preferences: preferences, memory: notes,
                                   knownTopics: useMemory ? memory.topics.prefix(50).map(\.name) : [],
                                   standing: standingNotes, typed: typed),
            messages: Prompts.messages(for: card, upTo: index, preferences: preferences),
            model: model, effort: effort, fast: fast)

        tasks[turnID] = Task { [weak self] in
            do {
                // The words first. If Claude ends them with the animate marker,
                // the animation is drawn afterwards, so the reader never waits for it.
                var filter = MarkerFilter()
                for try await event in engine.stream(request) {
                    if case .text(let text) = event {
                        let visible = filter.feed(text)
                        if !visible.isEmpty { self?.apply(.text(visible), cardID: cardID, turnID: turnID) }
                    } else {
                        self?.apply(event, cardID: cardID, turnID: turnID)
                    }
                }
                let tail = filter.finish()
                if !tail.isEmpty { self?.apply(.text(tail), cardID: cardID, turnID: turnID) }
                self?.file(cardID: cardID, turnID: turnID, under: filter.topics)
                // Only the person's own typed words can set or drop a standing note.
                if typed { self?.learn(remember: filter.remembered, forget: filter.forgotten) }

                if !Task.isCancelled, motion == .promised || (motion == .offered && filter.found) {
                    await self?.drawAnimation(engine: engine, cardID: cardID, turnID: turnID,
                                              model: model, effort: effort, fast: fast)
                }
                self?.finish(cardID, turnID, state: Task.isCancelled ? .stopped : .done, error: nil)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self?.finish(cardID, turnID, state: .stopped, error: nil)
                } else {
                    self?.finish(cardID, turnID, state: .failed, error: error.localizedDescription)
                }
            }
        }
    }

    /// Tidies the end of the answer and files the card under its topics.
    private func file(cardID: UUID, turnID: UUID, under topics: [String]) {
        flushDeltas()
        store.updateTurn(card: cardID, turn: turnID) { turn in
            while let last = turn.answer.last, last.isWhitespace { turn.answer.removeLast() }
        }
        guard !topics.isEmpty else { return }
        let updated = store.update(cardID) { card in
            var merged = card.topics ?? []
            for topic in topics where !merged.contains(where: { MemoryIndex.key($0) == MemoryIndex.key(topic) }) {
                merged.append(topic)
            }
            card.topics = Array(merged.prefix(6))
        }
        if let updated { link.broadcast(.card(updated)) }
    }

    // MARK: Filing older answers

    /// Finished answers with no topics: made before topics existed, or cut short.
    var unfiledCards: [Card] {
        store.cards.filter { card in
            (card.topics ?? []).isEmpty && card.turns.first?.state == .done && !(card.turns.first?.answer.isEmpty ?? true)
        }
    }

    /// Asks Claude to name topics for the answers that have none, thirty to a
    /// request, newest first, so they join the map and connect to the rest.
    func fileOlderAnswers() {
        guard !filingOlder else { return }
        guard let engine = makeEngine() else {
            filingNote = engineProblem ?? L("No answer engine is set up.")
            return
        }
        let pending = Array(unfiledCards.suffix(150).reversed())
        guard !pending.isEmpty else { return }
        filingOlder = true
        filingNote = nil
        let model = answerModelID
        Task { [weak self] in
            var filed = 0
            var failure: String?
            for start in stride(from: 0, to: pending.count, by: 30) {
                guard let self else { return }
                let batch = Array(pending[start..<min(start + 30, pending.count)])
                let list = batch.enumerated().map { offset, card in
                    let marked = card.snippet.replacingOccurrences(of: "\n", with: " ").prefix(220)
                    return "\(offset + 1). Marked: \"\(marked)\" Explanation: \(MemoryIndex.gist(of: card))"
                }.joined(separator: "\n")
                let request = EngineRequest(
                    system: Prompts.filingSystem(knownTopics: self.memory.topics.prefix(50).map(\.name)),
                    messages: [EngineMessage(role: "user", text: list)],
                    model: model, effort: "low", fast: false)
                var reply = ""
                do {
                    for try await event in engine.stream(request) {
                        switch event {
                        case .text(let text): reply += text
                        case .reset: reply = ""
                        default: break
                        }
                    }
                } catch {
                    failure = error.localizedDescription
                    break
                }
                for (number, topics) in Prompts.parseFiling(reply) where number >= 1 && number <= batch.count {
                    if let updated = self.store.update(batch[number - 1].id, { $0.topics = topics }) {
                        self.link.broadcast(.card(updated))
                        filed += 1
                    }
                }
                self.memory.rebuild(from: self.store.cards)
            }
            guard let self else { return }
            self.filingOlder = false
            self.filingNote = failure.map { L("Filed \(filed), then stopped: \($0)") }
            glossLog.info("memory: filed \(filed, privacy: .public) older answer(s) under topics")
        }
    }

    /// Second step of an animated answer: streams a `motion` block onto the
    /// end of the turn. If it fails, the written answer stands on its own.
    private func drawAnimation(engine: AnswerEngine, cardID: UUID, turnID: UUID,
                               model: String, effort: String, fast: Bool) async {
        guard let card = store.card(cardID), let index = card.turnIndex(turnID) else { return }
        let turn = card.turns[index]
        let words = turn.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }

        let request = EngineRequest(
            system: Prompts.motionSystem,
            messages: [EngineMessage(role: "user",
                                     text: Prompts.motionRequest(card: card, question: turn.question, explanation: words))],
            model: model, effort: effort, fast: fast, kind: "animation")

        func restoreWords(note: String?) {
            flushDeltas()
            if let restored = store.updateTurn(card: cardID, turn: turnID, {
                $0.answer = words
                if let note { $0.error = note }
            }) {
                link.broadcast(.turn(cardID: cardID, turn: restored))
            }
        }

        apply(.text("\n\n"), cardID: cardID, turnID: turnID)
        do {
            for try await event in engine.stream(request) {
                switch event {
                case .text(let text):
                    apply(.text(text), cardID: cardID, turnID: turnID)
                case .reset:
                    restoreWords(note: nil)
                    apply(.text("\n\n"), cardID: cardID, turnID: turnID)
                default:
                    break
                }
            }
            if Task.isCancelled {
                restoreWords(note: nil)
                return
            }
            flushDeltas()
            let drawn = store.card(cardID)?.turns.first(where: { $0.id == turnID })?.answer ?? words
            let extra = String(drawn.dropFirst(words.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if extra.contains("```motion") { return }

            // Not in the expected wrapping: rescue it if it is plainly a
            // document, otherwise show the words alone rather than raw markup.
            var repaired: String?
            if extra.contains("```html") {
                repaired = extra.replacingOccurrences(of: "```html", with: "```motion")
            } else if !extra.contains("```"), extra.contains("<svg") || extra.contains("<html") || extra.contains("<canvas") {
                repaired = "```motion\n" + extra + "\n```"
            }
            if let repaired {
                store.updateTurn(card: cardID, turn: turnID) { $0.answer = words + "\n\n" + repaired }
            } else {
                restoreWords(note: nil)
            }
        } catch {
            restoreWords(note: Task.isCancelled ? nil : L("The animation could not be drawn."))
        }
    }

    private func apply(_ event: EngineEvent, cardID: UUID, turnID: UUID) {
        switch event {
        case .thinking:
            break
        case .text(let text):
            if let turn = store.card(cardID)?.turns.first(where: { $0.id == turnID }), turn.answer.isEmpty {
                glossLog.info("first words after \(Date().timeIntervalSince(turn.startedAt), format: .fixed(precision: 1), privacy: .public)s")
            }
            store.updateTurn(card: cardID, turn: turnID) {
                $0.answer += text
                $0.state = .streaming
            }
            pendingDeltas[turnID, default: (cardID, "")].text += text
            scheduleFlush()
        case .reset:
            pendingDeltas[turnID] = nil
            if let turn = store.updateTurn(card: cardID, turn: turnID, { $0.answer = ""; $0.state = .waiting }) {
                link.broadcast(.turn(cardID: cardID, turn: turn))
            }
        case .model(let model):
            store.updateTurn(card: cardID, turn: turnID) { $0.model = model }
        case .truncated:
            store.updateTurn(card: cardID, turn: turnID) { $0.error = L("The answer was cut short at the length limit.") }
        }
    }

    /// Deltas arrive a few characters at a time; batch them so the phone gets
    /// about 25 updates a second instead of hundreds.
    private func scheduleFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            self?.flushTask = nil
            self?.flushDeltas()
        }
    }

    private func flushDeltas() {
        let batch = pendingDeltas
        pendingDeltas = [:]
        for (turnID, entry) in batch where !entry.text.isEmpty {
            link.broadcast(.delta(cardID: entry.cardID, turnID: turnID, text: entry.text))
        }
    }

    private func finish(_ cardID: UUID, _ turnID: UUID, state: TurnState, error: String?) {
        tasks[turnID] = nil
        pendingDeltas[turnID] = nil
        let finished = store.updateTurn(card: cardID, turn: turnID) {
            $0.state = state
            if let error { $0.error = error }
            $0.finishedAt = Date()
        }
        // The full turn goes out at the end, so a phone that missed a delta
        // still ends up with the exact answer.
        if let finished {
            link.broadcast(.turn(cardID: cardID, turn: finished))
            glossLog.info("answer \(state.rawValue, privacy: .public) after \(Date().timeIntervalSince(finished.startedAt), format: .fixed(precision: 1), privacy: .public)s, \(finished.answer.count, privacy: .public) characters\(finished.error.map { " (\($0))" } ?? "", privacy: .public)")
        }
    }

    func stop(cardID: UUID) {
        guard let card = store.card(cardID) else { return }
        for turn in card.turns where turn.state.isActive {
            tasks[turn.id]?.cancel()
        }
    }

    /// A typed follow-up, from a balloon or from the phone.
    func followUp(cardID: UUID, text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let lastMode = store.card(cardID)?.turns.last?.mode ?? mode
        addTurn(to: cardID, question: question, mode: lastMode, motion: motionOn, forceMotion: false)
    }

    /// Another pass over the same selection, in a mode or as an animation.
    /// Try again on a failed answer: the same pass again, with the question that was typed, not
    /// a fresh explanation of the selection.
    func retry(cardID: UUID, turnID: UUID) {
        guard let failed = store.card(cardID)?.turns.first(where: { $0.id == turnID }) else { return }
        addTurn(to: cardID, question: failed.question, mode: failed.mode, motion: motionOn, forceMotion: false)
    }

    func rerun(cardID: UUID, mode: GlossMode, animate: Bool) {
        // An older phone may still ask for an animation the Mac cannot draw: it gets the plain pass.
        let animate = animate && animationsAvailable
        addTurn(to: cardID, question: nil, mode: mode, motion: motionOn || animate, forceMotion: animate)
    }

    /// Removes cards everywhere: history, open balloons, linked phones.
    func delete(cardIDs ids: [UUID]) {
        if let chat = currentChatID, ids.contains(chat) { currentChatID = nil }
        for id in ids { stop(cardID: id) }
        balloons.forget(ids)
        store.remove(ids)
        link.broadcast(.removed(cardIDs: ids))
    }

    func clearHistory() {
        balloons.closeAll()
        let ids = store.cards.map(\.id)
        tasks.values.forEach { $0.cancel() }
        store.removeAll()
        link.broadcast(.removed(cardIDs: ids))
    }

    // MARK: - Phone

    private func greet(_ peer: UUID) {
        glossLog.info("companion linked: \(self.link.peers.first { $0.id == peer }?.name ?? "?", privacy: .private)")
        link.send(.hello(MacHello(name: macName, version: GlossLink.protocolVersion)), to: peer)
        link.send(.state(currentState), to: peer)
        link.send(.cards(Array(store.cards.suffix(40))), to: peer)
    }

    private func handle(_ message: PhoneMessage, from peer: UUID) {
        switch message {
        case .hello:
            break
        case .ping:
            link.send(.pong, to: peer)
        case .followUp(let cardID, let text):
            followUp(cardID: cardID, text: text)
        case .rerun(let cardID, let mode, let forceMotion):
            rerun(cardID: cardID, mode: mode, animate: forceMotion)
        case .ask(let text):
            let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !question.isEmpty else { return }
            startCard(snippet: question, source: CardSource(appName: "iPhone", bundleID: nil, kind: .phone), mode: .answer)
        case .stop(let cardID):
            stop(cardID: cardID)
        case .patch(let patch):
            if let value = patch.capturing { capturing = value }
            if let value = patch.mode { mode = value }
            if let value = patch.motion, animationsAvailable { motion = value }
            if let value = patch.translateTo { translateTo = value }
            if let value = patch.replyLanguage { replyLanguage = value }
            if let value = patch.style { style = value }
            if let value = patch.trigger { sendTrigger = value }
            if let value = patch.balloon { showOnMac = value }
            if let value = patch.chatPerSelection { chatPerSelection = value }
            if patch.newChat == true { newChat() }
            if let id = patch.presetID, let preset = presets.first(where: { $0.id == id }) { apply(preset) }
            if let index = patch.forgetNote { forgetNote(at: index) }
            if patch.clearNotes == true { standingNotes = [] }
        case .delete(let ids):
            delete(cardIDs: ids)
        }
    }

    // MARK: - Debug

    #if DEBUG
    private var renderWindows: [NSWindow] = []

    /// Draws the app's screens to PNG files without showing a window.
    private func renderPopover(to folder: String) {
        func draw(_ name: String, size: NSSize?, _ view: AnyView) {
            let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: size ?? host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            renderWindows.append(window)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: folder).appendingPathComponent("mac-\(name).png"))
            }
        }

        draw("main", size: nil, AnyView(MenuView()))
        for tab in SettingsTab.allCases {
            let state = SettingsState()
            state.tab = tab
            draw("settings-\(tab.rawValue)", size: SettingsWindowController.size, AnyView(SettingsView(state: state)))
        }
        let list = LibraryState()
        list.selection = store.cards.last?.id
        draw("history-list", size: NSSize(width: 1000, height: 660), AnyView(LibraryView(state: list)))
        let map = LibraryState()
        map.tab = .map
        draw("history-map", size: NSSize(width: 1000, height: 660), AnyView(LibraryView(state: map)))
        if let newest = store.cards.last {
            let expanded = BalloonState(cardID: newest.id)
            expanded.mode = .window
            draw("balloon", size: NSSize(width: BalloonController.width, height: 1150),
                 AnyView(BalloonView(state: expanded)))
        }
    }

    #endif
}
