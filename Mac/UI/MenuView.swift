import SwiftUI

enum MacTheme {
    static let marker = Color(red: 1.0, green: 0.85, blue: 0.30)
    static let markerInk = Color(red: 0.16, green: 0.13, blue: 0.02)
}

/// The popover under the menu bar icon: the on/off switch, anything that
/// needs attention, the two controls used most, and the latest answers.
/// Everything else lives in the settings and history windows.
struct MenuView: View {
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var store = AppModel.shared.store
    @State private var telling = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 14)

            VStack(spacing: 8) {
                if CaptureRoute.readsSelections, !model.accessibilityGranted {
                    Notice(symbol: "hand.raised.fill",
                           text: L("Glossbeam needs Accessibility access to read the text you select. In the list that opens, turn on Glossbeam."),
                           action: "Grant access") {
                        Accessibility.ask()
                    }
                }
                if model.needsSetup {
                    OpenGetStarted(model: model)
                } else if let problem = model.engineProblem {
                    Notice(symbol: "key.fill", text: problem, action: "Settings") {
                        SettingsWindowController.shared.show(tab: .answers)
                    }
                }
            }
            .padding(.horizontal, 12)

            Divider().padding(.vertical, 12)

            VStack(spacing: 10) {
                LabeledRow(label: "Mode") {
                    Picker("", selection: Binding(
                        get: { model.currentPreset?.id ?? "" },
                        set: { id in
                            if let preset = model.presets.first(where: { $0.id == id }) { model.apply(preset) }
                        })) {
                        ForEach(model.shownPresets) { preset in
                            Label(preset.shownName, systemImage: preset.symbol).tag(preset.id)
                        }
                        if model.currentPreset == nil {
                            Divider()
                            // Settings moved away from a mode: say which one, as the Modes tab does.
                            Text(model.changedPreset.map { L("\($0.shownName) (changed)") } ?? L("Custom settings")).tag("")
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("⌃⌥M steps to the next mode. Settings > Modes says what each one sets.")
                }

                LabeledRow(label: "When I select something") {
                    Picker("", selection: $model.mode) {
                        ForEach(GlossMode.allCases) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                LabeledRow(label: "Answer style") {
                    Picker("", selection: $model.style) {
                        ForEach(AnswerStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if !model.chatPerSelection {
                    LabeledRow(label: "Selections share one chat") {
                        Button("New chat  ⌃⌥N") { model.newChat() }
                            .controlSize(.small)
                    }
                }
            }
            .padding(.horizontal, 16)

            Divider().padding(.vertical, 12)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "text.cursor")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("Ask, or tell Glossbeam what you're working on…", text: $telling)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .onSubmit {
                            model.tell(telling)
                            telling = ""
                        }
                        // While answers are paused nothing would come of it: do not take the words and drop them.
                        .disabled(model.answersPaused)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .help("Say what you are working on and how you want answers, or ask a question. ⌃⌥T opens this box from anywhere.")

                ForEach(Array(model.standingNotes.enumerated()), id: \.offset) { index, note in
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(MacTheme.marker)
                            .padding(.top, 3)
                        Text(note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button {
                            model.forgetNote(at: index)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .help("Forget this")
                    }
                    .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 12)

            // An answer opens in a window from here, so the list goes when no answer window may open.
            if model.mayOpenAnswerWindows && !store.cards.isEmpty {
                Divider().padding(.vertical, 12)
                VStack(alignment: .leading, spacing: 6) {
                    Text("RECENT")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 4)
                    ForEach(store.cards.suffix(5).reversed()) { card in
                        Button {
                            model.balloons.open(cardID: card.id)
                        } label: {
                            RecentRow(card: card)
                        }
                        .buttonStyle(.plain)
                        .help("Open this answer in a window")
                    }
                }
                .padding(.horizontal, 12)
            }

            // On a line of its own: beside the footer's buttons it ran out of room in French and German.
            Text("⌃⌥G sends a selection")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 12)

            Divider().padding(.top, 8)

            HStack(spacing: 14) {
                Button("History") { LibraryWindowController.shared.show() }
                    .disabled(!model.answersOnMac)
                Button("Settings") { SettingsWindowController.shared.show() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 350)
    }

    private var header: some View {
        HStack(spacing: 11) {
            LogoTile(size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Glossbeam").font(.system(size: 15, weight: .semibold))
                Text(headline)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    // Two lines where the words are long, rather than cut short.
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle(L("Turn Glossbeam on or off"), isOn: $model.capturing)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.large)
                .help(L("Turn Glossbeam on or off"))
        }
    }

    private var headline: String {
        // The real blocker first: without Accessibility access the switch can't help.
        if CaptureRoute.readsSelections, !model.accessibilityGranted { return L("Waiting for Accessibility access") }
        // Off, the send key still works: say so, rather than a "Paused" that sounds like nothing does.
        guard model.capturing else { return L("Off. ⌃⌥G still sends a selection.") }
        if model.answersPaused { return L("Paused") }
        switch model.sendTrigger {
        case .immediately: return L("Answering what you select")
        case .confirm: return L("Select, then click the Send button")
        case .key: return L("Select, then \(model.sendKey.action)")
        }
    }
}

struct LogoTile: View {
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(MacTheme.marker)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "highlighter")
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(MacTheme.markerInk)
            }
    }
}

/// The first thing a new Mac shows: the two ways to get answers, each one press away.

/// The first thing a new Mac shows in the open edition: the three ways to answer, each one press away.
private struct OpenGetStarted: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Select text in any app and the answer opens beside it. Choose what answers:")
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Button("My Anthropic API key") { choose(.apiKey) }
                Button("My OpenAI API key") { choose(.openAIKey) }
                Button("Continue with ChatGPT") {
                    choose(.chatGPTPlan)
                    model.chatGPT.signIn()
                }
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MacTheme.marker.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Straight to the right box: Answers shows each one only when "Answer with" is set to it.
    private func choose(_ kind: AppModel.EngineKind) {
        model.engineKind = kind
        SettingsWindowController.shared.show(tab: .answers)
    }
}

private struct Notice: View {
    var symbol: String
    /// Already in the reader's language: some of these come from the model, not from a literal.
    var text: String
    var action: LocalizedStringKey?
    var perform: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(.orange)
                .frame(width: 22)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action {
                Button(action, action: perform).controlSize(.small)
            }
        }
        .padding(10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LabeledRow<Content: View>: View {
    var label: LocalizedStringKey
    var hint: LocalizedStringKey?
    @ViewBuilder var content: Content

    init(label: LocalizedStringKey, hint: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.label = label
        self.hint = hint
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 10) {
                Text(label)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                content
            }
            // The hint runs the full width under the row, so a wide control
            // never squeezes it into a narrow column.
            if let hint {
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct RecentRow: View {
    var card: Card

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(card.snippet.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Text(card.source.appName)
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private var color: Color {
        guard let state = card.turns.last?.state else { return .secondary }
        switch state {
        case .waiting, .streaming: return MacTheme.marker
        case .done: return .green
        case .failed: return .red
        case .stopped: return .secondary
        }
    }
}

