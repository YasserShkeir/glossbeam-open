import AppKit
import SwiftUI

/// What the history window is showing.
@MainActor
final class LibraryState: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case list = "List"
        case map = "Map"
        var id: String { rawValue }
    }

    @Published var selection: UUID?
    /// A topic key to narrow the list to.
    @Published var topic: String?
    @Published var query = ""
    @Published var tab: Tab = .list
}

/// The history window: everything you have marked, searchable, with the
/// topics that connect one answer to another and a map of them.
@MainActor
final class LibraryWindowController {
    static let shared = LibraryWindowController()

    let state = LibraryState()
    private var window: NSWindow?

    func hide() {
        window?.close()
    }

    func show(card: UUID? = nil, topic: String? = nil) {
        guard AppModel.shared.answersOnMac else { return }
        if let card {
            // Drop any filter, so the card asked for is in the list.
            state.selection = card
            state.topic = nil
            state.query = ""
            state.tab = .list
        }
        if let topic {
            state.topic = topic
            state.query = ""
            state.tab = .list
        }
        if window == nil {
            let created = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 660),
                                   styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                   backing: .buffered, defer: false)
            created.title = L("Glossbeam History")
            created.isReleasedWhenClosed = false
            created.minSize = NSSize(width: 780, height: 480)
            created.contentView = NSHostingView(rootView: LibraryView(state: state).glossMacLayoutDirection())
            created.center()
            created.setFrameAutosaveName("GlossbeamHistory")
            // History is a window full of answers: it follows "Leave answers out of screen sharing" too.
            CapturePrivacy.adopt(created)
            window = created
        }
        if state.selection == nil {
            state.selection = AppModel.shared.store.cards.last?.id
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct LibraryView: View {
    @ObservedObject var state: LibraryState
    @ObservedObject private var store = AppModel.shared.store
    @ObservedObject private var memory = AppModel.shared.memory
    @ObservedObject private var model = AppModel.shared

    /// Newest first, narrowed by the topic and the search box.
    private var cards: [Card] {
        let query = state.query.trimmingCharacters(in: .whitespaces)
        return store.cards.reversed().filter { card in
            if let topic = state.topic, !(card.topics ?? []).contains(where: { MemoryIndex.key($0) == topic }) {
                return false
            }
            guard !query.isEmpty else { return true }
            return card.snippet.localizedCaseInsensitiveContains(query)
                || card.turns.contains { $0.answer.localizedCaseInsensitiveContains(query) || ($0.question?.localizedCaseInsensitiveContains(query) ?? false) }
                || (card.topics ?? []).contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    private var days: [(day: Date, cards: [Card])] {
        let grouped = Dictionary(grouping: cards) { Calendar.current.startOfDay(for: $0.createdAt) }
        return grouped.keys.sorted(by: >).map { ($0, grouped[$0] ?? []) }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 330)
            Rectangle().fill(Theme.hairline).frame(width: 1)
            Group {
                if state.tab == .map {
                    GraphView(cards: store.cards, topics: memory.topics, revision: memory.revision,
                              onTopic: { key in
                                  state.topic = key
                                  state.tab = .list
                              },
                              onCard: { id in
                                  state.selection = id
                                  state.tab = .list
                              })
                } else if let id = state.selection, let card = store.card(id) {
                    CardDetail(card: card, state: state)
                        .id(card.id)
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "highlighter")
                            .font(.system(size: 26))
                            .foregroundStyle(Theme.inkFaint)
                        Text(store.cards.isEmpty ? "No answers yet" : "Choose an answer on the left")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.inkSoft)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.paper)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.inkFaint)
                    TextField("Search what you selected", text: $state.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                Picker("", selection: $state.tab) {
                    ForEach(LibraryState.Tab.allCases) { Text(LK($0.rawValue)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                if !memory.topics.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(memory.topics.prefix(14)) { topic in
                                TopicChip(name: topic.name, count: topic.count, active: state.topic == topic.key) {
                                    state.topic = state.topic == topic.key ? nil : topic.key
                                }
                            }
                        }
                    }
                }
            }
            .padding(14)

            if !model.unfiledCards.isEmpty || model.filingOlder {
                HStack(spacing: 8) {
                    if model.filingOlder {
                        ProgressView().controlSize(.small)
                        Text("Naming topics for older answers…")
                    } else {
                        Text(model.filingNote ?? L("Older answers with no topics yet: \(model.unfiledCards.count)"))
                            .lineLimit(2)
                        Spacer(minLength: 4)
                        Button("File them") { model.fileOlderAnswers() }
                            .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.inkSoft)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }

            Rectangle().fill(Theme.hairline).frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2, pinnedViews: []) {
                    ForEach(days, id: \.day) { group in
                        Text(Self.dayTitle(group.day))
                            .font(.system(size: 10.5, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(Theme.inkFaint)
                            .padding(.horizontal, 10)
                            .padding(.top, 12)
                            .padding(.bottom, 4)
                        ForEach(group.cards) { card in
                            Button {
                                state.selection = card.id
                                state.tab = .list
                            } label: {
                                LibraryRow(card: card, selected: state.selection == card.id && state.tab == .list)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if cards.isEmpty {
                        Text(store.cards.isEmpty ? "Answers appear here as you select text." : "Nothing matches.")
                            .font(.system(size: 12.5))
                            .foregroundStyle(Theme.inkFaint)
                            .padding(16)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
            }
        }
        .background(Theme.surface)
    }

    private static func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return L("TODAY") }
        if Calendar.current.isDateInYesterday(day) { return L("YESTERDAY") }
        return day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)).uppercased()
    }
}

struct TopicChip: View {
    var name: String
    var count: Int?
    var active = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(name)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                if let count, count > 1 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(active ? Theme.onMarker.opacity(0.7) : Theme.inkFaint)
                }
                if active {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                }
            }
            .foregroundStyle(active ? Theme.onMarker : Theme.inkSoft)
            .padding(.horizontal, 9)
            .frame(height: 23)
            .background(active ? Theme.marker : Theme.raised, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct LibraryRow: View {
    let card: Card
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(card.snippet.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 13, weight: .medium, design: .serif))
                .foregroundStyle(Theme.ink)
                .lineLimit(2)
            HStack(spacing: 5) {
                Text(card.source.appName)
                Text("·")
                Text(card.createdAt.formatted(date: .omitted, time: .shortened))
                if let topics = card.topics, !topics.isEmpty {
                    Text("·")
                    Text(topics.prefix(2).joined(separator: ", "))
                        .foregroundStyle(Theme.markerText)
                        .lineLimit(1)
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.inkFaint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .contentShape(Rectangle())
    }
}

/// One card in full: what was marked, every answer, and what it connects to.
private struct CardDetail: View {
    let card: Card
    @ObservedObject var state: LibraryState
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 8) {
                    Text(card.source.appName.uppercased())
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.6)
                    Text("·")
                    Text(card.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 11.5))
                    Spacer()
                    Button("Open in a window") { AppModel.shared.balloons.open(cardID: card.id) }
                        .controlSize(.small)
                        .disabled(!AppModel.shared.mayOpenAnswerWindows)
                        .help("A floating window you can keep beside your work")
                    Button("Delete") { confirmDelete = true }
                        .controlSize(.small)
                        .confirmationDialog("Delete this answer?", isPresented: $confirmDelete) {
                            Button("Delete", role: .destructive) {
                                state.selection = nil
                                AppModel.shared.delete(cardIDs: [card.id])
                            }
                        }
                }
                .foregroundStyle(Theme.inkFaint)

                Text(snippet)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                ForEach(Array(card.turns.enumerated()), id: \.element.id) { index, turn in
                    VStack(alignment: .leading, spacing: 10) {
                        if turn.marked == true, let text = turn.question {
                            Text(MarkedText.styled(text, size: 15))
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                                .padding(.top, 8)
                        } else if let question = turn.question {
                            Text(question)
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(Theme.ink)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Theme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        } else if index > 0 {
                            Label(turn.animate == true ? L("Animated") : turn.mode.passLabel,
                                  systemImage: turn.animate == true ? "sparkles" : turn.mode.symbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.markerText)
                        }
                        if !turn.answer.isEmpty {
                            MarkdownView(text: turn.answer)
                        } else if turn.state == .failed {
                            Text(turn.error ?? L("This answer failed."))
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.bad)
                        }
                    }
                }

                ConnectedSection(card: card,
                                 onOpen: { state.selection = $0 },
                                 onTopic: { state.topic = $0 })
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.glossScale, 0.88)
    }

    private var snippet: AttributedString {
        var text = AttributedString(card.snippet)
        text.font = .system(size: 16, weight: .medium, design: .serif)
        text.foregroundColor = Theme.ink
        if !card.source.isTyped { text.backgroundColor = Theme.markerWash }
        return text
    }
}

/// The topics a card is filed under and the earlier cards it connects to.
struct ConnectedSection: View {
    /// When a card was made, as "2 days ago" in the reader's language.
    private func relativeDate(_ date: Date) -> String {
        return date.formatted(.relative(presentation: .named))
    }

    let card: Card
    var compact = false
    var onOpen: (UUID) -> Void
    var onTopic: (String) -> Void

    @ObservedObject private var store = AppModel.shared.store
    @ObservedObject private var memory = AppModel.shared.memory

    var body: some View {
        let topics = card.topics ?? []
        let links = memory.connections(for: card, in: store.cards, limit: compact ? 2 : 6)
        if !topics.isEmpty || !links.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("CONNECTED")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.7)
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
                .foregroundStyle(Theme.inkFaint)

                if !topics.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(topics, id: \.self) { topic in
                                TopicChip(name: topic, count: memory.cardIDs(for: MemoryIndex.key(topic)).count) {
                                    onTopic(MemoryIndex.key(topic))
                                }
                            }
                        }
                    }
                }

                ForEach(links) { link in
                    Button {
                        onOpen(link.card.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(link.card.snippet.replacingOccurrences(of: "\n", with: " "))
                                .font(.system(size: compact ? 12 : 12.5, weight: .medium, design: .serif))
                                .foregroundStyle(Theme.ink)
                                .lineLimit(1)
                            Text(verbatim: "\(link.shared.isEmpty ? L("similar meaning") : link.shared.joined(separator: ", ")) · \(relativeDate(link.card.createdAt))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Theme.inkFaint)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.raised.opacity(0.7), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open this earlier answer")
                }
            }
        }
    }
}
