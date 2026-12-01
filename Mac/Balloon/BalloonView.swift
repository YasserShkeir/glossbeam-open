import SwiftUI

/// The balloon that opens beside a selection: what was selected, the
/// answer as it streams, a row of second passes, and a box for follow-ups.
struct BalloonView: View {
    @ObservedObject var state: BalloonState
    @ObservedObject private var store = AppModel.shared.store
    @ObservedObject private var memory = AppModel.shared.memory
    @State private var followUp = ""
    @State private var snippetOpen = false
    @State private var copied = false
    @FocusState private var typing: Bool

    private var card: Card? { store.card(state.cardID) }

    /// Where this balloon starts in the card: at the selection it was opened for.
    private var firstShown: Int {
        guard let card, let from = state.fromTurn else { return 0 }
        return card.turns.firstIndex { $0.id == from } ?? 0
    }

    /// How many earlier answers this one connects to.
    private var linkedCount: Int {
        guard let card else { return 0 }
        return memory.connections(for: card, in: store.cards, limit: 9).count
    }
    private var isWindow: Bool { state.mode == .window }
    /// A reading window grows to the full height; a balloon stops at a scroll height.
    private var fullReadingHeight: Bool {
        return isWindow
    }
    private var scale: CGFloat { (isWindow ? 0.9 : 0.8) * CGFloat(AppModel.shared.balloonTextScale) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .background(measure(ChromeHeight.self))
            Rectangle().fill(Theme.hairline).frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView {
                    content
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .padding(.bottom, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(measure(ContentHeight.self))
                }
                .onChange(of: card?.turns.count ?? 0) { old, new in
                    guard new > old, let last = card?.turns.last else { return }
                    Task {
                        try? await Task.sleep(for: .milliseconds(100))
                        withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(last.id, anchor: .top) }
                    }
                }
            }
            .frame(maxHeight: fullReadingHeight ? .infinity : BalloonController.maxScrollHeight)

            footer
                .background(measure(ChromeHeight.self))
                // As a bar only the top row shows. The footer folds to nothing instead of leaving,
                // so a follow-up being typed is still there when the balloon comes back.
                .frame(height: state.bar ? 0 : nil, alignment: .top)
                .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline))
        .environment(\.glossScale, scale)
        .onPreferenceChange(ChromeHeight.self) { chrome = $0; report() }
        .onPreferenceChange(ContentHeight.self) { contentHeight = $0; report() }
    }

    @State private var chrome: CGFloat = 0
    @State private var contentHeight: CGFloat = 0

    private func report() {
        // One for each hairline between the three parts.
        state.onMeasure?(chrome + 2, contentHeight)
    }

    private func measure<Key: PreferenceKey>(_ key: Key.Type) -> some View where Key.Value == CGFloat {
        GeometryReader { geometry in
            Color.clear.preference(key: key, value: geometry.size.height)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: card?.turns.last?.mode.symbol ?? "sparkle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.markerText)
            Text((card?.source.appName ?? "Glossbeam").uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.inkFaint)
                .lineLimit(1)
            if state.bar {
                // Stepped back: the buttons cannot be reached, so the row says which answer this is.
                Text(card?.snippet.replacingOccurrences(of: "\n", with: " ") ?? "")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.inkSoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 6)
                // The bar cannot be clicked, so it says how to bring the answer back.
                Text(verbatim: "⌃⌥B")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.inkFaint)
                    .padding(.trailing, 6)
            } else {
                Spacer(minLength: 8)
                if let card, !card.isActive, linkedCount > 0 {
                    // The connected answers sit under the answer; this gets to them in one click.
                    Button {
                        LibraryWindowController.shared.show(card: card.id)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 10, weight: .semibold))
                            Text("\(linkedCount) linked")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(Theme.markerText)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(Theme.markerWash, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Earlier answers this one connects to. Opens them in History.")
                }
                HeaderButton(symbol: state.mode == .pinned ? "pin.fill" : "pin",
                             help: state.mode == .pinned ? "Unpin" : "Pin: keep this on screen",
                             active: state.mode == .pinned) { state.onPin?() }
                HeaderButton(symbol: isWindow ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                             help: isWindow ? "Shrink to a pinned balloon" : "Expand into a window") { state.onExpand?() }
                HeaderButton(symbol: "xmark", help: "Close (Esc)") { state.onClose?() }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 34)
        .contentShape(Rectangle())
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let card {
            VStack(alignment: .leading, spacing: 12) {
                if !card.source.isTyped {
                    Text(snippet(firstShown > 0 ? (card.turns[firstShown].question ?? card.snippet) : card.snippet))
                        .readingDirection(of: card.snippet)
                        .lineSpacing(3)
                        .lineLimit(snippetOpen || isWindow ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .onTapGesture { snippetOpen.toggle() }
                        .help(snippetOpen ? "Show less" : "Show all of what you selected")
                }
                ForEach(Array(card.turns.enumerated()).filter { $0.offset >= firstShown }, id: \.element.id) { index, turn in
                    TurnBlock(card: card, turn: turn, isFirst: index == firstShown)
                        .id(turn.id)
                }
                if !card.isActive {
                    ConnectedSection(card: card, compact: true,
                                     onOpen: { AppModel.shared.balloons.open(cardID: $0) },
                                     onTopic: { LibraryWindowController.shared.show(topic: $0) })
                }
            }
        } else {
            Text("This answer was deleted.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.inkFaint)
        }
    }

    private func snippet(_ text: String) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.font = .system(size: 13.5 * (isWindow ? 1.08 : 1), weight: .medium, design: .serif)
        attributed.foregroundColor = Theme.ink
        attributed.backgroundColor = Theme.markerWash
        return attributed
    }

    /// Simpler, Animate, Translate and Copy, under a finished answer.
    private func passes(_ card: Card, compact: Bool) -> some View {
        HStack(spacing: 6) {
            PillButton(title: "Simpler", symbol: "lightbulb") { AppModel.shared.rerun(cardID: card.id, mode: .simplify, animate: false) }
            if AppModel.shared.animationsAvailable {
                PillButton(title: "Animate", symbol: "sparkles") {
                    AppModel.shared.rerun(cardID: card.id, mode: card.turns.last?.mode ?? .auto, animate: true)
                }
            }
            PillButton(title: "Translate", symbol: "character.bubble") { AppModel.shared.rerun(cardID: card.id, mode: .translate, animate: false) }
            PillButton(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc", iconOnly: compact) {
                Clipboard.copy(card.turns.last?.answer ?? "")
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            }
        }
        .padding(.horizontal, 12)
    }

    // MARK: Footer

    @ViewBuilder
    private var footer: some View {
        if let card {
            VStack(spacing: 8) {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                if card.isActive {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Answering…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.inkFaint)
                        Spacer()
                        PillButton(title: "Stop", symbol: "stop.fill") { AppModel.shared.stop(cardID: card.id) }
                    }
                    .padding(.horizontal, 12)
                } else if !(card.turns.last?.answer.isEmpty ?? true) {
                    // Second passes only make sense once there is an answer to work from. Where the words are
                    // long (German, French) the four do not fit a balloon: Copy then shows its icon alone.
                    ViewThatFits(in: .horizontal) {
                        passes(card, compact: false)
                        passes(card, compact: true)
                        ScrollView(.horizontal, showsIndicators: false) { passes(card, compact: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 6) {
                    TextField("Ask a follow-up…", text: $followUp)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .focused($typing)
                        .onSubmit(send)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Theme.onMarker)
                            .frame(width: 26, height: 26)
                            .background(Theme.marker, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(followUp.trimmingCharacters(in: .whitespaces).isEmpty)
                    .opacity(followUp.trimmingCharacters(in: .whitespaces).isEmpty ? 0.35 : 1)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
    }

    private func send() {
        let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        followUp = ""
        AppModel.shared.followUp(cardID: state.cardID, text: text)
    }
}

private struct ChromeHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value += nextValue() }
}

/// One answer inside a balloon.
private struct TurnBlock: View {
    let card: Card
    let turn: Turn
    let isFirst: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if turn.marked == true, let text = turn.question {
                // Marked later in the same chat. At the top of a balloon the header already shows it.
                if !isFirst {
                    Text(MarkedText.styled(text, size: 13.5))
                        .lineSpacing(3)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
            } else if let question = turn.question {
                HStack {
                    Spacer(minLength: 30)
                    Text(question)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
            } else if !isFirst {
                HStack(spacing: 8) {
                    Label(turn.animate == true ? L("Animated") : turn.mode.passLabel,
                          systemImage: turn.animate == true ? "sparkles" : turn.mode.symbol)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.markerText)
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
            }

            if turn.answer.isEmpty, turn.state.isActive {
                Thinking()
            } else if !turn.answer.isEmpty {
                MarkdownView(text: turn.answer)
            }

            if turn.state == .failed {
                VStack(alignment: .leading, spacing: 6) {
                    Label(turn.error ?? L("This answer failed."), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Group {
                        // Nothing set up to answer with: trying again can't work, so the button goes to the fix.
                        if AppModel.shared.engineProblem != nil {
                            Button("Open Settings") { SettingsWindowController.shared.show(tab: .answers) }
                        } else {
                            Button("Try again") { AppModel.shared.retry(cardID: card.id, turnID: turn.id) }
                        }
                    }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.markerText)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bad.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else if turn.state == .stopped {
                Text("Stopped")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.inkFaint)
            } else if turn.state == .done, let note = turn.error {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.warn)
            }
        }
    }
}

/// Shown between the selection and the first words of the answer.
private struct Thinking: View {
    @State private var phase = false
    private let widths: [CGFloat] = [210, 260, 150]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(0..<3, id: \.self) { row in
                Capsule()
                    .fill(Theme.markerWash)
                    .frame(width: phase ? widths[row] : 24, height: 9)
                    .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true).delay(Double(row) * 0.16), value: phase)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 3)
        .onAppear { phase = true }
    }
}

private struct HeaderButton: View {
    var symbol: String
    var help: LocalizedStringKey
    var active = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? Theme.markerText : Theme.inkSoft)
                .frame(width: 24, height: 24)
                .background(hovering ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct PillButton: View {
    var title: LocalizedStringKey
    var symbol: String
    /// The icon alone, with the title as its tooltip and spoken label.
    var iconOnly = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
                if !iconOnly {
                    Text(title).font(.system(size: 11.5, weight: .medium))
                }
            }
            .foregroundStyle(Theme.inkSoft)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Theme.raised, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(iconOnly ? Text(title) : Text(verbatim: ""))
        .accessibilityLabel(Text(title))
    }
}

/// Marked text, drawn the way a highlighter would leave it.
enum MarkedText {
    static func styled(_ text: String, size: CGFloat) -> AttributedString {
        var attributed = AttributedString(text)
        attributed.font = .system(size: size, weight: .medium, design: .serif)
        attributed.foregroundColor = Theme.ink
        attributed.backgroundColor = Theme.markerWash
        return attributed
    }
}
