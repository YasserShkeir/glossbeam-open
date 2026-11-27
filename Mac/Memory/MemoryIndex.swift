import Foundation
import NaturalLanguage

/// The local memory: how the things you have marked connect to each other.
///
/// Every answer is filed under a few topics (Claude names them; see
/// `Prompts.topicsInstruction`). Two cards connect when they share a topic,
/// and more strongly when the topic is a rare one. Cards with no topic in
/// common can still connect when their text is close in meaning, judged by
/// the sentence embedding that ships with macOS. Nothing here leaves the Mac.
@MainActor
final class MemoryIndex: ObservableObject {
    struct Topic: Identifiable, Hashable {
        /// The form used for matching: lowercased, simple plurals folded.
        let key: String
        /// The form to show, as first seen.
        let name: String
        let count: Int
        var id: String { key }
    }

    struct Connection: Identifiable {
        let card: Card
        /// Topic names the two cards share. Empty when only the meaning is close.
        let shared: [String]
        let score: Double
        var id: UUID { card.id }
    }

    /// Bumped whenever the index is rebuilt, so views know to refresh.
    @Published private(set) var revision = 0
    private(set) var topics: [Topic] = []

    private var cardsByTopic: [String: [UUID]] = [:]
    private var names: [String: String] = [:]
    private var vectors: [UUID: [Double]] = [:]
    /// Each card's marked text, normalized, so repeats can be told from relatives cheaply.
    private var texts: [UUID: String] = [:]
    private let embedding = NLEmbedding.sentenceEmbedding(for: .english)

    // MARK: Building

    func rebuild(from cards: [Card]) {
        var byTopic: [String: [UUID]] = [:]
        var display: [String: String] = [:]
        for card in cards {
            for topic in card.topics ?? [] {
                let key = Self.key(topic)
                guard !key.isEmpty else { continue }
                byTopic[key, default: []].append(card.id)
                if display[key] == nil { display[key] = topic }
            }
        }
        cardsByTopic = byTopic
        names = display
        texts = Dictionary(cards.map { ($0.id, Self.normalized($0.snippet)) }, uniquingKeysWith: { first, _ in first })
        topics = byTopic
            .map { Topic(key: $0.key, name: display[$0.key] ?? $0.key, count: $0.value.count) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }

        // Meaning vectors, a few at a time so a long history never stalls the app.
        let live = Set(cards.map(\.id))
        vectors = vectors.filter { live.contains($0.key) }
        var budget = 40
        for card in cards.reversed() where vectors[card.id] == nil && budget > 0 {
            if let vector = vector(for: card.snippet) {
                vectors[card.id] = vector
            }
            budget -= 1
        }
        revision += 1
    }

    nonisolated static func key(_ topic: String) -> String {
        var key = topic.lowercased()
            .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        // "closures" and "closure" are one topic.
        if key.count > 4, key.hasSuffix("s"), !key.hasSuffix("ss"), !key.hasSuffix("us"), !key.hasSuffix("is") {
            key.removeLast()
        }
        return key
    }

    /// Text reduced to its letters and digits, for telling a repeat from a relative.
    nonisolated static func normalized(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(400))
    }

    func name(for key: String) -> String {
        names[key] ?? key
    }

    func cardIDs(for key: String) -> [UUID] {
        cardsByTopic[key] ?? []
    }

    // MARK: Connections

    /// Earlier cards connected to this one, strongest first.
    func connections(for card: Card, in cards: [Card], limit: Int = 4) -> [Connection] {
        let own = Set((card.topics ?? []).map(Self.key))
        let ownVector = vectors[card.id]
        var found: [Connection] = []
        let ownText = Self.normalized(card.snippet)
        for other in cards where other.id != card.id && (texts[other.id] ?? Self.normalized(other.snippet)) != ownText {
            let shared = (other.topics ?? []).map(Self.key).filter { own.contains($0) }
            var score = shared.reduce(0.0) { $0 + rarity(of: $1) }
            let closeness = similarity(ownVector, vectors[other.id])
            if closeness > 0.45 { score += (closeness - 0.45) * 2 }
            guard !shared.isEmpty || closeness >= 0.62 else { continue }
            found.append(Connection(card: other, shared: Array(Set(shared)).map(name(for:)).sorted(), score: score))
        }
        return Array(found.sorted { $0.score != $1.score ? $0.score > $1.score : $0.card.createdAt > $1.card.createdAt }.prefix(limit))
    }

    /// Earlier cards a new selection relates to, before it has topics of its
    /// own: a known topic's name appears in it, or its meaning is close.
    func recall(text: String, in cards: [Card], excluding: UUID?, limit: Int = 3) -> [Connection] {
        let lowered = " " + text.lowercased() + " "
        let words = Set(lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { Self.key(String($0)) })
        let mentioned = Set(topics.map(\.key).filter { key in
            key.contains(" ") ? lowered.contains(key) : words.contains(key)
        })
        let query = vector(for: text)
        var found: [Connection] = []
        for card in cards where card.id != excluding && card.turns.first?.state == .done {
            let shared = (card.topics ?? []).map(Self.key).filter { mentioned.contains($0) }
            var score = shared.reduce(0.0) { $0 + rarity(of: $1) }
            let closeness = similarity(query, vectors[card.id])
            if closeness > 0.5 { score += (closeness - 0.5) * 2 }
            guard !shared.isEmpty || closeness >= 0.66 else { continue }
            found.append(Connection(card: card, shared: Array(Set(shared)).map(name(for:)).sorted(), score: score))
        }
        return Array(found.sorted { $0.score != $1.score ? $0.score > $1.score : $0.card.createdAt > $1.card.createdAt }.prefix(limit))
    }

    /// One line saying what a card was about, for history rows and for memory notes.
    nonisolated static func gist(of card: Card) -> String {
        let answer = card.turns.first?.answer ?? ""
        let line = answer.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("#") } ?? ""
        let plain = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        return plain.count > 180 ? String(plain.prefix(180)) + "…" : plain
    }

    // MARK: Meaning

    /// A topic that few cards share says more than one that many do.
    private func rarity(of key: String) -> Double {
        1 / log2(1 + Double(max(1, cardsByTopic[key]?.count ?? 1)))
    }

    private func vector(for text: String) -> [Double]? {
        let sample = String(text.prefix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard sample.count >= 3 else { return nil }
        return embedding?.vector(for: sample)
    }

    private func similarity(_ a: [Double]?, _ b: [Double]?) -> Double {
        guard let a, let b, a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, lengthA = 0.0, lengthB = 0.0
        for index in a.indices {
            dot += a[index] * b[index]
            lengthA += a[index] * a[index]
            lengthB += b[index] * b[index]
        }
        guard lengthA > 0, lengthB > 0 else { return 0 }
        return dot / (lengthA.squareRoot() * lengthB.squareRoot())
    }
}
