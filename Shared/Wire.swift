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

