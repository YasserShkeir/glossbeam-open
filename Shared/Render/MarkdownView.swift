import SwiftUI

/// Renders an answer. Safe to call on every streamed chunk: blocks keep their
/// position as text arrives, so SwiftUI only redraws the one still growing.
struct MarkdownView: View {
    let text: String

    var body: some View {
        MarkdownBlocks(blocks: MarkdownParser.parse(text))
            .readingDirection(of: text)
    }
}

struct MarkdownBlocks: View {
    let blocks: [MDBlock]
    var spacing: CGFloat = 13

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                BlockView(block: block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BlockView: View {
    let block: MDBlock
    @Environment(\.glossScale) private var scale

    var body: some View {
        switch block {
        case .heading(let level, let text):
            Text(Inline.render(text, size: headingSize(level) * scale, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, level <= 2 ? 5 : 1)

        case .paragraph(let text):
            if let callout = Callout(text) {
                CalloutView(callout: callout)
            } else {
                Text(Inline.render(text, size: 17 * scale))
                    .lineSpacing(5 * scale)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

        case .code(let language, let code, let isOpen):
            CodeBlockView(language: language, code: code, isOpen: isOpen)

        case .motion(let html, let isOpen):
            MotionBlock(html: html, isOpen: isOpen)

        case .quote(let inner):
            HStack(alignment: .top, spacing: 13) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Theme.marker)
                    .frame(width: 3)
                MarkdownBlocks(blocks: inner, spacing: 9)
                    .opacity(0.86)
            }
            .fixedSize(horizontal: false, vertical: true)

        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 8 * scale) {
                ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text(ordered ? "\(start + offset)." : "•")
                            .font(.system(size: (ordered ? 16 : 17) * scale, weight: ordered ? .medium : .bold))
                            .monospacedDigit()
                            .foregroundStyle(Theme.markerText)
                            .frame(minWidth: (ordered ? 22 : 12) * scale, alignment: ordered ? .trailing : .center)
                        MarkdownBlocks(blocks: item, spacing: 8)
                    }
                }
            }

        case .table(let header, let rows):
            TableBlock(header: header, rows: rows)

        case .rule:
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 1)
                .padding(.vertical, 4)
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 23
        case 2: return 20.5
        case 3: return 18.5
        default: return 17
        }
    }
}

/// A labelled line some answer styles use: "**Remember:** …" and
/// "**Next step:** …" (ADHD-friendly), "**Check yourself:** …" (Tutor),
/// "**In short:** …" (Dyslexia-friendly), "**Result:** …" (Step by step),
/// "**Like this:** …" (Plain words). It gets a box of its own, so the one
/// thing worth keeping is the easiest thing on the screen to find.
struct Callout {
    let label: String
    let symbol: String
    let body: String

    init?(_ paragraph: String) {
        // Accepts the label in any of the app's languages, with the colon inside or
        // outside the bold, and with the space French puts before it.
        for kind in CalloutLabels.kinds {
            for name in kind.names.values {
                for prefix in ["**\(name):**", "**\(name) :**", "**\(name)\u{00A0}:**", "**\(name)\u{202F}:**", "**\(name)**:", "**\(name)** :", "**\(name)：**"]
                where paragraph.lowercased().hasPrefix(prefix.lowercased()) {
                    let rest = paragraph.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                    guard !rest.isEmpty else { return nil }
                    label = name
                    symbol = kind.symbol
                    body = rest
                    return
                }
            }
        }
        return nil
    }
}

private struct CalloutView: View {
    let callout: Callout
    @Environment(\.glossScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: callout.symbol)
                .font(.system(size: 14 * scale, weight: .semibold))
                .foregroundStyle(Theme.markerText)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Text(callout.label.uppercased())
                    .font(.system(size: 11.5 * scale, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(Theme.markerText)
                Text(Inline.render(callout.body, size: 17 * scale, weight: .medium))
                    .lineSpacing(5 * scale)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.markerWash.opacity(0.5), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.marker.opacity(0.35)))
    }
}

private struct TableBlock: View {
    let header: [String]
    let rows: [[String]]
    @Environment(\.glossScale) private var scale

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        self.cell(cell, isHeader: true)
                    }
                }
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Rectangle()
                        .fill(Theme.hairline)
                        .frame(height: 1)
                        .gridCellColumns(max(header.count, 1))
                    GridRow {
                        ForEach(0..<max(header.count, 1), id: \.self) { column in
                            self.cell(column < row.count ? row[column] : "", isHeader: false)
                        }
                    }
                }
            }
            .background(Theme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline))
        }
    }

    private func cell(_ text: String, isHeader: Bool) -> some View {
        Text(Inline.render(text.isEmpty ? " " : text, size: 14.5 * scale, weight: isHeader ? .semibold : .regular))
            .foregroundStyle(Theme.ink)
            .lineSpacing(3)
            .frame(maxWidth: 230 * scale, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isHeader ? Theme.raised : Color.clear)
    }
}

/// Inline Markdown: bold, italic, inline code, links, strikethrough.
enum Inline {
    static func render(_ source: String, size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> AttributedString {
        let flattened = source.replacingOccurrences(of: "\n", with: " ")
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        options.failurePolicy = .returnPartiallyParsedIfPossible
        var text = (try? AttributedString(markdown: flattened, options: options)) ?? AttributedString(flattened)

        let runs = text.runs.map { (range: $0.range, intent: $0.inlinePresentationIntent ?? [], isLink: $0.link != nil) }
        for run in runs {
            let strong = run.intent.contains(.stronglyEmphasized)
            if run.intent.contains(.code) {
                text[run.range].font = .system(size: size * 0.9, weight: .regular, design: .monospaced)
                text[run.range].backgroundColor = Theme.inlineCode
            } else {
                var font = Font.system(size: size, weight: strong ? (weight == .regular ? .semibold : .bold) : weight, design: design)
                if run.intent.contains(.emphasized) { font = font.italic() }
                text[run.range].font = font
            }
            if run.intent.contains(.strikethrough) {
                text[run.range].strikethroughStyle = .single
            }
            if run.isLink {
                text[run.range].foregroundColor = Theme.link
                text[run.range].underlineStyle = .single
            }
            // The fonts above already carry the emphasis.
            text[run.range].inlinePresentationIntent = nil
        }
        return text
    }
}
