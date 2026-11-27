import Foundation

// Messages exchanged over the link. Both ends are Swift, so the synthesized
// Codable form is the wire format; bump GlossLink.protocolVersion on any change.

struct MacHello: Codable, Sendable {
    var name: String
    var version: Int
}

struct MacState: Codable, Equatable, Sendable {
    var capturing: Bool
    var mode: GlossMode
    var motion: Bool
    var translateTo: String
    var replyLanguage: String
    /// Optional so an app one version behind still reads the message.
    var style: AnswerStyle?
    var trigger: SendTrigger?
    /// How to say "press the send key" on this Mac: "⌃⌥G" or "double-tap ⌥".
    var sendKeyLabel: String?
    /// "API key · Opus 5.5"
    var engineLabel: String
    /// Something the user has to fix on the Mac before answers can flow.
    var problem: String?
    /// Whether answers also open in a balloon on the Mac. False is companion mode.
    var balloon: Bool?
    /// The keys on the Mac that scroll the answer here, such as "⌃⌥". Nil when they are off.
    var scrollKeysLabel: String?
    /// False when selections continue one chat instead of each starting their own.
    var chatPerSelection: Bool?
    /// The key on the Mac that starts a new chat, when selections share one.
    var newChatKey: String?
    /// The modes the Mac offers, and the one its settings match now (nil when none does).
    var presets: [PresetBrief]?
    var presetID: String?
    /// What the person has told Glossbeam about their work and how they want answers.
    var notes: [String]?
    /// False when the Mac's way of answering cannot draw animations: only Claude does. Nil from an older Mac, which can.
    var animations: Bool?
    /// Who the text goes to: `AnswerProvider`'s raw value. Nil from an older Mac, which answers with Claude.
    var provider: String?
}

/// Whose model answers. The names are theirs and are the same in every language.
enum AnswerProvider: String, Sendable {
    case anthropic, openai

    /// For a sentence: "Share text with Claude?"
    var name: String { self == .anthropic ? "Claude" : "OpenAI" }
    /// For the sentence that says where text goes: the model and the company behind it.
    var fullName: String { self == .anthropic ? L("Claude by Anthropic") : "OpenAI" }
    /// Animated explanations are drawn by Claude only.
    var drawsAnimations: Bool { self == .anthropic }
}

/// A mode, as much as the companion needs to list it.
struct PresetBrief: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var blurb: String
}

/// A push from the Mac's keyboard that moves the companion's view, so an
/// answer can be read to the end without reaching for the device.
enum Nudge: String, Codable, Sendable {
    case down, up, top, bottom
    /// The newer answer, and the older one.
    case next, previous
}

struct StatePatch: Codable, Sendable {
    var capturing: Bool?
    var mode: GlossMode?
    var motion: Bool?
    var translateTo: String?
    var replyLanguage: String?
    var style: AnswerStyle?
    var trigger: SendTrigger?
    var balloon: Bool?
    var chatPerSelection: Bool?
    /// True asks the Mac to end the chat in progress, so the next selection starts a new one.
    var newChat: Bool?
    /// Switch the Mac to this mode.
    var presetID: String?
    /// Drop the note at this position (counting from 0), or all of them.
    var forgetNote: Int?
    var clearNotes: Bool?
}

struct PhoneHello: Codable, Sendable {
    var name: String
    var version: Int
}

enum MacMessage: Codable, Sendable {
    case hello(MacHello)
    case state(MacState)
    /// Snapshot of recent cards, sent when a phone connects.
    case cards([Card])
    /// A new or replaced card.
    case card(Card)
    /// A new or replaced turn inside a card.
    case turn(cardID: UUID, turn: Turn)
    /// Streamed answer text to append.
    case delta(cardID: UUID, turnID: UUID, text: String)
    case removed(cardIDs: [UUID])
    case pong
    /// Scroll the answer on show, or move to the one beside it.
    case nudge(Nudge)
    /// A short line to show for a moment, such as "New chat".
    case notice(String)
}

enum PhoneMessage: Codable, Sendable {
    case hello(PhoneHello)
    case followUp(cardID: UUID, text: String)
    case rerun(cardID: UUID, mode: GlossMode, motion: Bool)
    case ask(text: String)
    case stop(cardID: UUID)
    case patch(StatePatch)
    case delete(cardIDs: [UUID])
    case ping
}
