import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case modes, answers, display, memory, capture, apps, general

    var id: String { rawValue }

    /// The tabs on show, in order. What is read and where (once "Capture" and "Apps") is one tab, "Reading";
    /// the companion's tab appears where a phone can be linked, or while it is the one open.
    static func shown(companion: Bool, selected: SettingsTab) -> [SettingsTab] {
        [.answers, .capture, .display, .memory, .modes, .general]
    }

    var title: String {
        switch self {
        case .modes: return L("Modes")
        case .answers: return L("Answers")
        case .display: return L("Display")
        case .memory: return L("Memory")
        case .capture: return L("Reading")
        case .apps: return L("Apps")
        case .general: return L("General")
        }
    }

    var symbol: String {
        switch self {
        case .modes: return "square.stack.3d.up"
        case .answers: return "sparkles"
        case .display: return "text.bubble"
        case .memory: return "point.3.connected.trianglepath.dotted"
        case .capture: return "highlighter"
        case .apps: return "square.grid.2x2"
        case .general: return "gearshape"
        }
    }
}

@MainActor
final class SettingsState: ObservableObject {
    @Published var tab: SettingsTab = .answers
}

/// The settings window: six tabs, one or two screenfuls each (seven where an iPhone or iPad can be linked).
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    let state = SettingsState()
    private var window: NSWindow?
    static let size = NSSize(width: 700, height: 640)

    func show(tab: SettingsTab? = nil) {
        if let tab { state.tab = tab }
        if window == nil {
            let created = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size),
                                   styleMask: [.titled, .closable, .miniaturizable],
                                   backing: .buffered, defer: false)
            created.title = L("Glossbeam Settings")
            created.isReleasedWhenClosed = false
            created.contentView = NSHostingView(rootView: SettingsView(state: state).glossMacLayoutDirection())
            created.center()
            window = created
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    @ObservedObject var state: SettingsState
    @ObservedObject private var model = AppModel.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsTab.shown(companion: model.companionAllowed, selected: state.tab)) { tab in
                    TabButton(tab: tab, selected: state.tab == tab || (tab == .capture && state.tab == .apps)) { state.tab = tab }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch state.tab {
                    case .modes: ModesTab(model: model)
                    case .answers: AnswersTab(model: model)
                    case .display: DisplayTab(model: model)
                    case .memory: MemoryTab(model: model)
                    // "Reading": when a selection is sent, then where it is read. `.apps` still opens here, for anything that names it.
                    case .capture, .apps:
                        CaptureTab(model: model)
                        AppsTab(model: model)
                    case .general: GeneralTab(model: model)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(width: SettingsWindowController.size.width, height: SettingsWindowController.size.height)
    }
}

private struct TabButton: View {
    let tab: SettingsTab
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 17, weight: .medium))
                    .frame(height: 20)
                Text(tab.title)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(selected ? MacTheme.marker.opacity(0.22) : (hovering ? Color.primary.opacity(0.05) : Color.clear),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Building blocks

/// A titled group of rows on one rounded card, with hairlines between rows.
private struct SettingsGroup<Content: View>: View {
    var title: LocalizedStringKey
    var footnote: LocalizedStringKey?
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey, footnote: LocalizedStringKey? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footnote = footnote
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 0) {
                _VariadicView.Tree(Separated()) { content }
            }
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
            if let footnote {
                Text(footnote)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 2)
            }
        }
    }
}

/// Puts a hairline between each pair of rows in a group.
private struct Separated: _VariadicView_MultiViewRoot {
    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        ForEach(children) { child in
            child
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            if child.id != last {
                Divider().padding(.leading, 14)
            }
        }
    }
}

/// A label, an optional line of explanation under it, and a control on the right.
private struct Row<Control: View>: View {
    var label: LocalizedStringKey
    var symbol: String?
    var hint: Text?
    @ViewBuilder var control: Control

    init(_ label: LocalizedStringKey, symbol: String? = nil, hint: LocalizedStringKey? = nil, @ViewBuilder control: () -> Control) {
        self.label = label
        self.symbol = symbol
        self.hint = hint.map { Text($0) }
        self.control = control()
    }

    /// For a hint that is already in the reader's language (built from parts, or read from a setting).
    init(_ label: LocalizedStringKey, symbol: String? = nil, hintText: String?, @ViewBuilder control: () -> Control) {
        self.label = label
        self.symbol = symbol
        self.hint = hintText.map { Text(verbatim: $0) }
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            // A small picture of what the setting is about, so a tab can be scanned before it is read.
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                if let hint {
                    hint
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
    }
}

private struct Switch: View {
    @Binding var isOn: Bool
    var body: some View {
        Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden()
    }
}

private struct AppList: View {
    @Binding var apps: [String]
    var excluding: [String]
    var removeHelp: LocalizedStringKey

    var body: some View {
        ForEach(apps, id: \.self) { bundleID in
            HStack {
                Text(AppNames.name(for: bundleID)).font(.system(size: 13))
                Spacer()
                Button {
                    apps.removeAll { $0 == bundleID }
                } label: {
                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(removeHelp)
            }
        }
        Menu("Add a running app…") {
            ForEach(running, id: \.bundleID) { app in
                Button(app.name) { apps.append(app.bundleID) }
            }
        }
        .fixedSize()
    }

    private var running: [(name: String, bundleID: String)] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (name: String, bundleID: String)? in
                guard let bundleID = app.bundleIdentifier, !excluding.contains(bundleID), !apps.contains(bundleID) else { return nil }
                return (app.localizedName ?? bundleID, bundleID)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// "Continue with ChatGPT", and once signed in: whose plan is in use, where to manage it, and the way out.
/// The wording and the button follow OpenAI's guidelines for apps that use a ChatGPT plan.
private struct ChatGPTPlanBlock: View {
    @ObservedObject var account: ChatGPTAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let saved = account.credentials {
                HStack(spacing: 10) {
                    Label(saved.email.map { L("Signed in as \($0)") } ?? L("Signed in to ChatGPT"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("Sign out") { account.signOut() }
                }
                HStack(spacing: 6) {
                    Text("Using ChatGPT plan")
                    Text(verbatim: "·")
                    Link("Manage usage", destination: ChatGPTSignIn.manageUsage)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            } else if account.signingIn {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for you to finish in the browser…")
                    Spacer()
                    Button("Cancel") { account.cancelSignIn() }
                }
            } else {
                Button("Continue with ChatGPT") { account.signIn() }
                    .controlSize(.large)
            }
            if let notice = account.notice {
                Text(verbatim: notice)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Answers use your ChatGPT Plus or Pro plan. Your text goes straight to OpenAI, and Glossbeam charges nothing for it.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label("With OpenAI, answers come without animations. Only Claude draws them.", systemImage: "play.slash")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
        .alert("You're using your ChatGPT plan", isPresented: $account.welcome) {
            Button("Got it") {}
            Button("Manage usage") { NSWorkspace.shared.open(ChatGPTSignIn.manageUsage) }
        } message: {
            Text("Answers in Glossbeam now count towards your ChatGPT plan's usage. You can see that usage, and set a limit for Glossbeam, in ChatGPT's settings.")
        }
    }
}

// MARK: - Tabs

private struct AnswersTab: View {
    @ObservedObject var model: AppModel
    @State private var keyDraft = ""
    @State private var openAIKeyDraft = ""

    /// Under Model: what the choice costs, where it costs the plan's credits.
    private var modelHint: LocalizedStringKey? {
        return nil
    }

    var body: some View {
        SettingsGroup("Where answers come from") {
            Row("Answer with", symbol: "sparkles", hintText: L("Answers come from \(model.engineKind.provider.fullName).")) {
                Picker("", selection: $model.engineKind) {
                    ForEach(AppModel.EngineKind.available) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            switch model.engineKind {
            case .apiKey:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        SecureField(model.hasAPIKey ? "Key saved. Paste a new one to replace it" : "sk-ant-…", text: $keyDraft)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            model.setAPIKey(keyDraft)
                            keyDraft = ""
                        }
                        .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        if model.hasAPIKey {
                            Button("Remove") { model.setAPIKey("") }
                        }
                    }
                    Text(model.hasAPIKey ? "Stored in your Mac's Keychain. Your text goes straight to Anthropic."
                                         : "Create a key at platform.claude.com. It stays in your Mac's Keychain, and your text goes straight to Anthropic.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            case .openAIKey:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        SecureField(model.hasOpenAIKey ? "Key saved. Paste a new one to replace it" : "sk-…", text: $openAIKeyDraft)
                            .textFieldStyle(.roundedBorder)
                        Button("Save") {
                            model.setOpenAIKey(openAIKeyDraft)
                            openAIKeyDraft = ""
                        }
                        .disabled(openAIKeyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        if model.hasOpenAIKey {
                            Button("Remove") { model.setOpenAIKey("") }
                        }
                    }
                    Text(model.hasOpenAIKey ? "Stored in your Mac's Keychain. Your text goes straight to OpenAI."
                                            : "Create a key at platform.openai.com. It stays in your Mac's Keychain, and your text goes straight to OpenAI.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Label("With OpenAI, answers come without animations. Only Claude draws them.", systemImage: "play.slash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            case .chatGPTPlan:
                ChatGPTPlanBlock(account: model.chatGPT)
            }
        }


        SettingsGroup("The answer") {
            Row("Model", symbol: "cpu", hint: modelHint) {
                if model.engineKind == .openAIKey {
                    Picker("", selection: $model.openAIModelID) {
                        ForEach(OpenAICatalog.all) { Text("\($0.name) · \($0.note)").tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                } else if model.engineKind == .chatGPTPlan {
                    if model.chatGPT.models.isEmpty {
                        Text("Sign in to see the models your plan offers.")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    } else {
                        // The plan decides what is on offer, so the list is OpenAI's, in its order.
                        Picker("", selection: $model.chatGPTModelID) {
                            ForEach(model.chatGPT.models) { Text(verbatim: $0.name).tag($0.id) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                } else {
                    Picker("", selection: $model.modelID) {
                        ForEach(ModelCatalog.all) { Text("\($0.name) · \($0.note)").tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Row("Depth", symbol: "speedometer", hint: "Quick answers start soonest. Deep thinks longer first.") {
                Picker("", selection: $model.depth) {
                    ForEach(AppModel.Depth.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if model.engineKind == .apiKey, ModelCatalog.supportsFastMode(model.modelID) {
                Row("Fast mode", symbol: "bolt", hint: "Same model, faster output, at twice the price.") {
                    Switch(isOn: $model.fastMode)
                }
            }
            Row("Answer style", symbol: "textformat", hintText: model.style.blurb) {
                Picker("", selection: $model.style) {
                    ForEach(AnswerStyle.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }

        SettingsGroup("Your own instructions", footnote: "Added to every request. Say who you are, what to always include, or what to leave out: \"I am a nurse\", \"UK spelling\", \"always give the units\".") {
            TextEditor(text: $model.ownInstructions)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .frame(height: 58)
                .overlay(alignment: .topLeading) {
                    if model.ownInstructions.isEmpty {
                        Text("Nothing added")
                            .font(.system(size: 13))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
        }

        SettingsGroup("Language") {
            Row("Reply in", symbol: "globe") {
                Picker("", selection: $model.replyLanguage) {
                    Text(LK(GlossLanguages.sameAsSelection)).tag(GlossLanguages.sameAsSelection)
                    Divider()
                    ForEach(AppModel.languages, id: \.self) { Text(LK($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Row("Translate into", symbol: "character.bubble") {
                Picker("", selection: $model.translateTo) {
                    ForEach(AppModel.languages, id: \.self) { Text(LK($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }
}

// MARK: Modes

private struct ModesTab: View {
    @ObservedObject var model: AppModel
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("A mode sets several things at once: where answers appear, when a selection is sent, how chats are kept and how answers are written.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("⌃⌥M next mode")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }

        VStack(spacing: 8) {
            ForEach(model.shownPresets) { preset in
                ModeCard(preset: preset, isCurrent: model.currentPreset?.id == preset.id, model: model)
            }
        }

        SettingsGroup(model.currentPreset == nil ? "Your settings match no mode" : "A mode of your own",
                      footnote: "Set things up the way you like in the other tabs, then save them here under a name. Model, languages, keys and the app lists are not part of a mode.") {
            HStack(spacing: 8) {
                TextField("Name, such as Reading or Work", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(save)
                Button("Save current settings as a mode", action: save)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func save() {
        model.saveCurrentAsPreset(named: newName)
        newName = ""
    }
}

private struct ModeCard: View {
    let preset: Preset
    let isCurrent: Bool
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: preset.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isCurrent ? MacTheme.markerInk : Color.secondary)
                .frame(width: 32, height: 32)
                .background(isCurrent ? MacTheme.marker : Color.primary.opacity(0.07),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(preset.shownName).font(.system(size: 13, weight: .semibold))
                    if preset.isChanged {
                        Text("changed")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                }
                Text(preset.shownBlurb)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(preset.values.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isCurrent {
                // Ink for the words, so they read on the pale card; the yellow stays on the check alone.
                Label {
                    Text("In use").foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "checkmark").foregroundStyle(MacTheme.marker)
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.top, 6)
            } else {
                Button("Use") { model.apply(preset) }
                    .padding(.top, 2)
            }
            Menu {
                Button("Replace with my current settings") { model.updatePreset(preset.id) }
                    .disabled(isCurrent)
                if preset.isChanged {
                    Button("Put back the original") { model.resetPreset(preset.id) }
                }
                if !preset.isBuiltIn {
                    Divider()
                    Button("Delete", role: .destructive) { model.deletePreset(preset.id) }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.top, 5)
            .help("Change or remove this mode")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isCurrent ? MacTheme.marker.opacity(0.1) : Color.primary.opacity(0.045),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(isCurrent ? MacTheme.marker.opacity(0.7) : Color.primary.opacity(0.07)))
    }
}

// MARK: Display

/// A short bar standing in for a line of text in the small drawings.
private func artBar(_ width: CGFloat, _ color: Color, height: CGFloat = 6) -> some View {
    RoundedRectangle(cornerRadius: height / 2).fill(color).frame(width: width, height: height)
}


/// What you see beside what a screen share gets. With the setting on, the balloon is missing
/// from the second screen. It plays as a short loop: the line is marked, the answer opens.
/// With Reduce Motion it stays still on the finished picture.
private struct ShareArt: View {
    let hidden: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Phase: CaseIterable { case answered, cleared, marked }

    var body: some View {
        if reduceMotion {
            pair(.answered)
        } else {
            // The first phase is the finished picture, so that is what shows before anything moves.
            PhaseAnimator(Phase.allCases) { phase in
                pair(phase)
            } animation: { phase in
                switch phase {
                case .answered: .easeOut(duration: 0.25).delay(0.35)
                case .cleared: .easeIn(duration: 0.2).delay(2.6)
                case .marked: .easeOut(duration: 0.45).delay(0.5)
                }
            }
        }
    }

    private func pair(_ phase: Phase) -> some View {
        HStack(alignment: .top, spacing: 12) {
            screen("You see", balloon: true, phase: phase)
            screen("Example screen share", balloon: !hidden, phase: phase)
        }
    }

    private func screen(_ title: LocalizedStringKey, balloon: Bool, phase: Phase) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 7) {
                    artBar(112, .primary.opacity(0.18))
                    artBar(88, phase == .cleared ? .primary.opacity(0.18) : MacTheme.marker.opacity(0.85))
                    artBar(100, .primary.opacity(0.18))
                    artBar(70, .primary.opacity(0.18))
                }
                .padding(12)
                Group {
                    if balloon {
                        VStack(alignment: .leading, spacing: 4) {
                            artBar(48, .primary.opacity(0.6), height: 4)
                            artBar(62, .primary.opacity(0.28), height: 3)
                            artBar(42, .primary.opacity(0.28), height: 3)
                        }
                        .padding(8)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.28)))
                        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                    } else {
                        // Where the balloon is on your screen: the share has nothing there.
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .frame(width: 78, height: 37)
                    }
                }
                .offset(x: 30, y: 38)
                .opacity(phase == .answered ? 1 : 0)
                .scaleEffect(phase == .answered ? 1 : 0.92, anchor: .topLeading)
            }
            .frame(width: 140, height: 88, alignment: .topLeading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 140, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One plain fact about screen sharing, with a small picture in front.
private struct ShareNote: View {
    let symbol: String
    let text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}


private struct DisplayTab: View {
    @ObservedObject var model: AppModel

    private var hidingPlanHint: LocalizedStringKey? {
        return nil
    }

    /// The reader's choice. Turning it on needs a plan that includes it; turning it off never does.
    private var hidingChoice: Binding<Bool> {
        Binding(get: { model.hideFromCapture },
                set: { wanted in
                    if !wanted || model.captureHidingAllowed { model.hideFromCapture = wanted }
                })
    }

    var body: some View {
        // Where answers appear: beside the selection, or on a linked iPhone or iPad. The open edition
        // has no companion, so answers always open beside the selection and there is nothing to choose.

        SettingsGroup("Sharing your screen", footnote: "Ask macOS to leave answer windows out of captures. Some screen-sharing and recording apps may still show them.") {
            HStack(alignment: .center, spacing: 18) {
                ShareArt(hidden: model.hidesFromCapture)
                VStack(alignment: .leading, spacing: 8) {
                    ShareNote(symbol: "eye", text: "Your selection still shows. The highlight is part of the screen.")
                    ShareNote(symbol: "keyboard", text: "Typing in a balloon takes the keyboard away from the page under it, and a web page can notice that.")
                    ShareNote(symbol: "macwindow.on.rectangle", text: "Other apps can still tell that a Glossbeam window is open.")
                }
            }
            Row("Leave answers out of screen sharing", symbol: "eye.slash", hint: hidingPlanHint) {
                Switch(isOn: hidingChoice)
                    // It can always be turned off.
                    .disabled(!model.captureHidingAllowed && !model.hideFromCapture)
            }
        }

        SettingsGroup("The answer", footnote: model.answersOnMac
                      ? "Esc or a new selection closes a balloon. Pin one to keep it above other windows; expand one to make it a window."
                      : nil) {
            Row("When I select something", symbol: "cursorarrow.rays") {
                Picker("", selection: $model.mode) {
                    ForEach(GlossMode.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if model.animationsAvailable {
                Row("Animated explanations", symbol: "play.rectangle", hint: "Claude may add a small animation when the idea is a process. It arrives after the words.") {
                    Switch(isOn: $model.motion)
                }
            } else {
                // Still in its place, switched off and saying why, so nobody hunts for a setting that went missing.
                Row("Animated explanations", symbol: "play.rectangle", hint: "Only Claude draws animations. To use them, choose My Anthropic API key under Answers.") {
                    Switch(isOn: .constant(false))
                        .disabled(true)
                        .opacity(0.5)
                }
            }
            Row("Text size", symbol: "textformat.size", hint: "In the balloon and in answer windows. Takes effect on the next answer.") {
                Picker("", selection: $model.balloonTextScale) {
                    Text("Small").tag(0.9)
                    Text("Standard").tag(1.0)
                    Text("Large").tag(1.15)
                    Text("Larger").tag(1.3)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if model.answersOnMac {
                Row("When I click elsewhere", symbol: "cursorarrow.click", hintText: model.clickElsewhere.hint) {
                    Picker("", selection: $model.clickElsewhere) {
                        ForEach(AppModel.ClickElsewhere.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            Row("Scroll the answer from the keyboard", symbol: "arrow.up.arrow.down", hintText: scrollHint) {
                Picker("", selection: $model.scrollKeys) {
                    ForEach(AppModel.ScrollKeys.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }

    }

    /// What the scroll keys do. ← and → only mean something on a linked iPhone or iPad.
    private var scrollHint: String {
        guard let keys = model.scrollKeys.label else { return L("No keys scroll the answer.") }
        return L("\(keys)↓ and \(keys)↑ scroll the answer in the balloon; hold to keep going.")
    }

}

// MARK: Memory

private struct MemoryTab: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var store = AppModel.shared.store
    @ObservedObject private var memory = AppModel.shared.memory
    @State private var confirmClear = false

    var body: some View {
        SettingsGroup("Memory", footnote: "Turning this off stops related history and topics from being added to new requests. The current chat and your standing instructions can still be sent to \(model.engineKind.provider.name).") {
            Row("Connect new answers to what I selected before", symbol: "link",
                hintText: L("\(model.engineKind.provider.name) may receive excerpts from up to three earlier selections, their source app names and answer summaries, and topic names from your history.")) {
                Switch(isOn: $model.useMemory)
            }
        }

        SettingsGroup("What you have told Glossbeam", footnote: toldFootnote) {
            if model.standingNotes.isEmpty {
                Row("Nothing yet") {
                    Button("Tell Glossbeam…") { TellPanel.shared.show() }
                }
            } else {
                ForEach(Array(model.standingNotes.enumerated()), id: \.offset) { index, note in
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(MacTheme.marker)
                            .padding(.top, 3)
                        Text(note)
                            .font(.system(size: 13))
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Forget") { model.forgetNote(at: index) }
                            .controlSize(.small)
                    }
                }
                HStack {
                    Button("Tell Glossbeam…") { TellPanel.shared.show() }
                    Spacer()
                    Button("Forget all") { model.standingNotes = [] }
                }
            }
        }

        SettingsGroup("History") {
            Row("History", symbol: "clock.arrow.circlepath", hint: "Answers: \(store.cards.count.formatted()) · Topics: \(memory.topics.count.formatted())") {
                Button("Open history") { LibraryWindowController.shared.show() }
                    .disabled(!model.answersOnMac)
            }
            if !model.unfiledCards.isEmpty || model.filingOlder {
                Row("File older answers", symbol: "tray.full",
                    hintText: model.filingNote ?? L("Answers with no topics yet: \(model.unfiledCards.count.formatted()). File them sends \(model.engineKind.provider.name) excerpts and answer summaries from up to 30 earlier answers per request.")) {
                    if model.filingOlder {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("File them") { model.fileOlderAnswers() }
                    }
                }
            }
            Row("Clear history", symbol: "trash", hint: clearHint) {
                Button("Clear…") { confirmClear = true }
                    .confirmationDialog("Clear all history?", isPresented: $confirmClear) {
                        Button("Clear history", role: .destructive) { model.clearHistory() }
                    }
            }
        }
    }

    /// The ask box on a phone is one more place to type, where a phone can be linked.
    private var toldFootnote: LocalizedStringKey {
        return "Type to Glossbeam to say what you are working on and how you want answers: \"I'm solving practice problems. Give me the solution in Python with comments.\" It keeps to that for everything you select until you tell it otherwise (\"use Java instead\", \"I'm done with that\"). Type with ⌃⌥T or in the menu bar. Text you select can never add a note."
    }

    private var clearHint: LocalizedStringKey {
        return "Deletes every answer kept on this Mac."
    }
}

private struct CaptureTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        sending
        chats
        strays
    }


    @ViewBuilder private var sending: some View {
        SettingsGroup("Sending") {
            Row("Send a selection", symbol: "paperplane", hintText: model.effectiveSendTrigger.blurb) {
                Picker("", selection: $model.sendTrigger) {
                    ForEach(SendTrigger.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Row("Send key", symbol: "keyboard", hint: "Sends whatever is selected, in any mode. A double-tap is two quick taps of that key on its own.") {
                Picker("", selection: $model.sendKey) {
                    ForEach(AppModel.SendKey.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if model.automaticCopiesAvailable {
                Row("Also answer what I copy", symbol: "doc.on.doc", hint: "Anything you copy with ⌘C is answered too.") {
                    Switch(isOn: $model.sendCopies)
                }
            }
        }
    }

    @ViewBuilder private var chats: some View {
        SettingsGroup("Chats") {
            Row("Start a new chat for every selection", symbol: "bubble.left.and.bubble.right",
                hint: chatsHint) {
                Switch(isOn: $model.chatPerSelection)
            }
        }
    }

    private var chatsHint: LocalizedStringKey {
        if model.chatPerSelection {
            return "Each selection gets a chat of its own. Turn this off to keep selections in one chat, so each answer can build on the last."
        }
        return "Selections continue one chat. ⌃⌥N starts a new one; so does New chat in the menu bar. A chat also closes by itself after \(AppModel.maxChatTurns) answers."
    }

    @ViewBuilder private var strays: some View {
        if model.effectiveSendTrigger != .key {
            SettingsGroup("Leaving out stray selections", footnote: "The send key ignores these, because pressing it is asking.") {
                Row("Smallest selection", symbol: "text.cursor") {
                    Picker("", selection: $model.minimumSelection) {
                        ForEach(AppModel.MinimumSelection.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if model.sendTrigger == .immediately {
                    Row("Wait before sending", symbol: "timer", hint: "Typing or clicking during the wait calls the send off.") {
                        Picker("", selection: $model.settleDelay) {
                            Text("No wait").tag(0.0)
                            Text("Half a second").tag(0.5)
                            Text("1 second").tag(1.0)
                            Text("2 seconds").tag(2.0)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                Row("Skip text boxes and editors", symbol: "square.and.pencil", hint: "Ignores selections made where you type.") {
                    Switch(isOn: $model.skipEditable)
                }
            }
        }
    }
}

private struct AppsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        reading
    }

    @ViewBuilder private var reading: some View {
        SettingsGroup("Read selections in", footnote: "The send key works in every app except the ones under Never read in.") {
            Picker("", selection: $model.appRule) {
                ForEach(AppModel.AppRule.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if model.appRule == .only {
                AppList(apps: $model.includedApps, excluding: model.excludedApps, removeHelp: "Stop reading this app")
            }
        }

        SettingsGroup("Never read in", footnote: "Password fields are never read, in any app.") {
            AppList(apps: $model.excludedApps, excluding: [], removeHelp: "Stop ignoring this app")
        }

        SettingsGroup("Apps that hide their selection") {
            Row("Use Copy when an app hides its selection", symbol: "doc.on.clipboard", hint: copyHint) {
                Switch(isOn: model.mayPressCopy ? $model.clipboardFallback : .constant(false))
                    .disabled(!model.mayPressCopy)
            }
        }
    }

    private var copyHint: LocalizedStringKey {
        return "Some apps do not report what is selected. Glossbeam then presses the app's own Copy and puts your clipboard back. Clipboard managers may record it."
    }
}

// MARK: Companion


// MARK: General

private struct GeneralTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        SettingsGroup("Glossbeam") {
            Row("Glossbeam on", symbol: "power", hint: "The same switch as at the top of the menu. ⌃⌥⇧G turns Glossbeam on or off from anywhere.") {
                Switch(isOn: $model.capturing)
            }
            Row("Open at login", symbol: "arrow.up.forward.app") {
                Toggle("", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(.switch).labelsHidden()
            }
            Row("Language", symbol: "globe",
                hint: "Glossbeam follows your Mac's language. To set a different one for Glossbeam alone, use System Settings > General > Language & Region > Applications.") {
                Button(AppLanguage.all.first { $0.code == AppLanguage.current }?.name ?? "English") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .help("Open Language & Region")
            }
            Row("Show Glossbeam in the menu bar", symbol: "menubar.rectangle",
                hint: model.showMenuBarIcon
                    ? "Turn this off to hide the icon. Glossbeam keeps working without it."
                    : "The icon is hidden and Glossbeam is still working. To get back to this window, open Glossbeam again from Spotlight or the Applications folder. ⌃⌥⇧G still turns Glossbeam on and off.") {
                Switch(isOn: $model.showMenuBarIcon)
            }
            Row("Accessibility access", symbol: "accessibility",
                hint: model.accessibilityGranted ? "Granted. This is how Glossbeam reads what you select."
                                                 : "Needed before Glossbeam can read what you select.") {
                if model.accessibilityGranted {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                } else {
                    Button("Grant access") { Accessibility.ask() }
                }
            }
        }

        SettingsGroup("Quit") {
            Row("Quit Glossbeam", symbol: "xmark.circle", hint: "Stops reading selections and closes every answer on this Mac.") {
                Button("Quit") { NSApp.terminate(nil) }
            }
        }

        VStack(alignment: .leading, spacing: 4) {
            // The same name as the official app, so the edition is said here, where people look when they write in.
            Text("Glossbeam \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""), open edition")
            Text(shortcuts)
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
    }

    /// Every shortcut that is switched on, on one line.
    private var shortcuts: String {
        var parts = [L("⌃⌥G send"), L("⌃⌥⇧G Glossbeam on or off"), L("⌃⌥M next mode"), L("⌃⌥T tell Glossbeam")]
        if let keys = model.scrollKeys.label {
            parts.append(L("\(keys)↑↓ scroll"))
        }
        if !model.chatPerSelection { parts.append(L("⌃⌥N new chat")) }
        if model.answersOnMac { parts.append(L("⌃⌥B show or hide the answer")) }
        return parts.joined(separator: "   ·   ")
    }
}


/// Sign-in and what is left, for the Glossbeam subscription.
