import Foundation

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

/// A push from the keyboard that moves the answer on show, so it can be read
/// to the end without reaching for the mouse.
enum Nudge: String, Codable, Sendable {
    case down, up, top, bottom
    /// The newer answer, and the older one.
    case next, previous
}

/// What Glossbeam should do with a selection.
enum GlossMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, explain, answer, simplify, summarize, translate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return L("Auto")
        case .explain: return L("Explain")
        case .answer: return L("Answer")
        case .simplify: return L("Simplify")
        case .summarize: return L("Summarize")
        case .translate: return L("Translate")
        }
    }

    var symbol: String {
        switch self {
        case .auto: return "sparkle"
        case .explain: return "text.magnifyingglass"
        case .answer: return "checkmark.bubble"
        case .simplify: return "lightbulb"
        case .summarize: return "text.alignleft"
        case .translate: return "character.bubble"
        }
    }

    var blurb: String {
        switch self {
        case .auto: return L("Answers questions, explains everything else")
        case .explain: return L("What it means and why it matters")
        case .answer: return L("Treat the selection as a question")
        case .simplify: return L("Plain words and one example")
        case .summarize: return L("The main point, then the details")
        case .translate: return L("Into your chosen language")
        }
    }

    /// Label for a second pass over the same selection.
    var passLabel: String {
        switch self {
        case .auto: return L("Another pass")
        case .explain: return L("Explained")
        case .answer: return L("Answered")
        case .simplify: return L("Simplified")
        case .summarize: return L("Summarized")
        case .translate: return L("Translated")
        }
    }
}

/// When a selection is sent to the model.
enum SendTrigger: String, Codable, CaseIterable, Identifiable, Sendable {
    /// As soon as it is made.
    case immediately
    /// After a click on the button that appears beside it (or the send key).
    case confirm
    /// Only when the send key is pressed.
    case key

    var id: String { rawValue }

    var title: String {
        switch self {
        case .immediately: return L("Right away")
        case .confirm: return L("After I confirm")
        case .key: return L("Only with the key")
        }
    }

    var blurb: String {
        switch self {
        case .immediately: return L("Every selection is sent as soon as you make it.")
        case .confirm: return L("A small Send button appears beside your selection. Click it, or press the send key, to send. Ignore it and nothing is sent.")
        case .key: return L("Nothing is sent until you press the send key.")
        }
    }
}

/// How an answer is laid out, whatever the mode.
enum AnswerStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard
    /// The gist in a sentence or two.
    case brief
    /// Everyday words and one comparison, for someone new to the subject.
    case plain
    /// Numbered steps in the order things happen.
    case steps
    /// Dense and precise, for someone who works in the field.
    case expert
    /// Explains, then asks one question to check the idea landed.
    case tutor
    /// Built for readers with ADHD: the point first, small chunks, the same
    /// shape every time.
    case adhd
    /// Built for readers with dyslexia: short plain sentences, one idea a line.
    case dyslexia

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return L("Standard")
        case .brief: return L("Brief")
        case .plain: return L("Plain words")
        case .steps: return L("Step by step")
        case .expert: return L("Expert")
        case .tutor: return L("Tutor")
        case .adhd: return L("ADHD-friendly")
        case .dyslexia: return L("Dyslexia-friendly")
        }
    }

    var blurb: String {
        switch self {
        case .standard: return L("A direct answer with supporting detail.")
        case .brief: return L("The gist in one or two sentences. Nothing else.")
        case .plain: return L("Everyday words and one comparison from daily life, for a subject that is new to you.")
        case .steps: return L("Numbered steps, one idea each, in the order things happen.")
        case .expert: return L("Dense and precise, in the field's own terms. No basics, no analogies.")
        case .tutor: return L("Explains the idea, then asks one question so you can check you have it.")
        case .adhd: return L("The point first in bold, a few short bullets, one thing to remember. The same layout every time.")
        case .dyslexia: return L("Short plain sentences, one idea per line, generous spacing, and the point repeated at the end.")
        }
    }
}

struct CardSource: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        /// `typed` is typed on the Mac. `phone` is typed on a linked iPhone or iPad; the open edition
        /// links none, but keeps the case so every history file reads the same.
        case selection, hotkey, clipboard, phone, typed
    }

    /// The person wrote this themselves, rather than marking it somewhere.
    var isTyped: Bool { kind == .phone || kind == .typed }

    var appName: String
    var bundleID: String?
    var kind: Kind
}

enum TurnState: String, Codable, Sendable {
    case waiting, streaming, done, failed, stopped

    var isActive: Bool { self == .waiting || self == .streaming }
}

/// One answer. The first turn of a card is the gloss of the selection itself;
/// later turns are follow-up questions or second passes in another mode.
struct Turn: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    /// nil = a pass over the selection; otherwise the follow-up the user typed.
    var question: String?
    var mode: GlossMode
    /// Whether an animation may accompany this answer.
    var motion: Bool
    /// True when the user asked for this pass as an animation.
    var animate: Bool?
    /// True when `question` is text marked later in the same chat, not something typed.
    var marked: Bool?
    /// The app that later text was marked in.
    var markedIn: String?
    var answer = ""
    var state: TurnState = .waiting
    var error: String?
    var model: String?
    var startedAt = Date()
    var finishedAt: Date?
}

struct Card: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var createdAt = Date()
    var snippet: String
    var source: CardSource
    var turns: [Turn] = []
    /// What the selection was about, in two to four short names. These are
    /// how cards connect to each other in the local memory.
    var topics: [String]?

    var isActive: Bool { turns.contains { $0.state.isActive } }
}

extension Card {
    func turnIndex(_ id: UUID) -> Int? { turns.firstIndex { $0.id == id } }
}

enum GlossLanguages {
    static let sameAsSelection = "Same as selection"
    static let all = ["English", "Arabic", "French", "Spanish", "German", "Italian", "Portuguese",
                      "Turkish", "Russian", "Chinese", "Japanese", "Korean", "Hindi"]
}
