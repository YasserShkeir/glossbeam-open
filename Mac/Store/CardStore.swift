import Foundation

/// The Mac's record of recent cards, and the source of truth for them.
@MainActor
final class CardStore: ObservableObject {
    @Published private(set) var cards: [Card] = []

    /// How many cards the history keeps. Old ones fall off the far end.
    private static let limit = 2_000
    private var saveTask: Task<Void, Never>?

    private var fileURL: URL {
        Self.supportDirectory.appendingPathComponent("cards.json")
    }

    static var supportDirectory: URL {
        #if DEBUG
        // A test instance can keep its files apart from the installed app's.
        if let override = UserDefaults.standard.string(forKey: "debugSupportDirectory") {
            let directory = URL(fileURLWithPath: override, isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        }
        #endif
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // A folder of its own: the Glossbeam downloaded from glossbeam.com keeps its history in
        // "Glossbeam", and the two never share or overwrite each other's.
        let directory = base.appendingPathComponent("Glossbeam Open", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              var loaded = try? JSONDecoder().decode([Card].self, from: data) else { return }
        // Anything still "streaming" in the file was cut off by a quit.
        for cardIndex in loaded.indices {
            for turnIndex in loaded[cardIndex].turns.indices where loaded[cardIndex].turns[turnIndex].state.isActive {
                loaded[cardIndex].turns[turnIndex].state = .stopped
            }
        }
        cards = loaded
    }

    func card(_ id: UUID) -> Card? {
        cards.first { $0.id == id }
    }

    func add(_ card: Card) {
        cards.append(card)
        if cards.count > Self.limit {
            cards.removeFirst(cards.count - Self.limit)
        }
        scheduleSave()
    }

    @discardableResult
    func update(_ id: UUID, _ change: (inout Card) -> Void) -> Card? {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return nil }
        change(&cards[index])
        scheduleSave()
        return cards[index]
    }

    @discardableResult
    func updateTurn(card cardID: UUID, turn turnID: UUID, _ change: (inout Turn) -> Void) -> Turn? {
        guard let cardIndex = cards.firstIndex(where: { $0.id == cardID }),
              let turnIndex = cards[cardIndex].turnIndex(turnID) else { return nil }
        change(&cards[cardIndex].turns[turnIndex])
        scheduleSave()
        return cards[cardIndex].turns[turnIndex]
    }

    func remove(_ ids: [UUID]) {
        let doomed = Set(ids)
        cards.removeAll { doomed.contains($0.id) }
        scheduleSave()
    }

    func removeAll() {
        cards = []
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        guard let data = try? JSONEncoder().encode(cards) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
