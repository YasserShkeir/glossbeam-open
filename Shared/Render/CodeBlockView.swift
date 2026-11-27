import SwiftUI

struct CodeBlockView: View {
    let language: String?
    let code: String
    let isOpen: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.glossScale) private var scale
    @State private var copied = false
    @State private var wrap = false

    var body: some View {
        content
            // Code reads left to right in every language.
            .environment(\.layoutDirection, .leftToRight)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.inkFaint)
                Spacer()
                Button {
                    wrap.toggle()
                } label: {
                    Image(systemName: wrap ? "arrow.left.and.right" : "text.append")
                        .font(.system(size: 13, weight: .medium))
                }
                .accessibilityLabel(wrap ? "Scroll long lines" : "Wrap long lines")
                Button {
                    Clipboard.copy(code)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        Text(copied ? "Copied" : "Copy")
                    }
                    .font(.system(size: 12, weight: .medium))
                }
            }
            .foregroundStyle(Theme.inkSoft)
            .buttonStyle(.plain)
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 9)

            Rectangle().fill(Theme.hairline).frame(height: 1)

            if wrap {
                codeText
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(14)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    codeText
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(14)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.hairline))
    }

    private var label: String {
        guard let language, !language.isEmpty else { return "code" }
        return language
    }

    private var codeText: some View {
        Text(SyntaxHighlighter.highlight(code.isEmpty ? " " : code, language: language, dark: colorScheme == .dark))
            .font(.system(size: 13.5 * scale, design: .monospaced))
            .lineSpacing(3.5)
            .textSelection(.enabled)
    }
}
