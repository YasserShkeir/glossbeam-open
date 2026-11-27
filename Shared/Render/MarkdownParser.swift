import Foundation

/// The block structure of an answer.
indirect enum MDBlock: Equatable {
    case heading(level: Int, text: String)
    case paragraph(String)
    /// `isOpen` is true while the closing fence has not streamed in yet.
    case code(language: String?, code: String, isOpen: Bool)
    /// An animation: a fenced block tagged `motion` holding an HTML document.
    case motion(html: String, isOpen: Bool)
    case quote([MDBlock])
    case list(ordered: Bool, start: Int, items: [[MDBlock]])
    case table(header: [String], rows: [[String]])
    case rule
}

/// A small Markdown block parser built for text that is still arriving: an
/// unfinished fence, list or table renders as far as it has got.
enum MarkdownParser {
    static func parse(_ text: String) -> [MDBlock] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        return parse(lines, depth: 0)
    }

    private static func parse(_ lines: [String], depth: Int) -> [MDBlock] {
        var blocks: [MDBlock] = []
        var paragraph: [String] = []
        var index = 0

        func flush() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph = []
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let fence = Fence(line) {
                flush()
                var body: [String] = []
                var cursor = index + 1
                var closed = false
                while cursor < lines.count {
                    if fence.isClosed(by: lines[cursor]) {
                        closed = true
                        break
                    }
                    body.append(lines[cursor])
                    cursor += 1
                }
                let code = body.map { dropIndent($0, upTo: fence.indent) }.joined(separator: "\n")
                if fence.language == "motion" {
                    blocks.append(.motion(html: code, isOpen: !closed))
                } else {
                    blocks.append(.code(language: fence.language, code: code, isOpen: !closed))
                }
                index = closed ? cursor + 1 : cursor
                continue
            }

            if trimmed.isEmpty {
                flush()
                index += 1
                continue
            }

            if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
                index += 1
                continue
            }

            if isRule(trimmed) {
                flush()
                blocks.append(.rule)
                index += 1
                continue
            }

            if trimmed.hasPrefix(">"), depth < 4 {
                flush()
                var inner: [String] = []
                while index < lines.count {
                    let candidate = lines[index].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var content = candidate.dropFirst()
                    if content.hasPrefix(" ") { content = content.dropFirst() }
                    inner.append(String(content))
                    index += 1
                }
                blocks.append(.quote(parse(inner, depth: depth + 1)))
                continue
            }

            if let marker = ListMarker(line), depth < 6 {
                flush()
                let (list, next) = parseList(lines, from: index, first: marker, depth: depth)
                blocks.append(list)
                index = next
                continue
            }

            if trimmed.contains("|"), index + 1 < lines.count, isTableDivider(lines[index + 1]) {
                flush()
                let header = cells(trimmed)
                var rows: [[String]] = []
                index += 2
                while index < lines.count {
                    let row = lines[index].trimmingCharacters(in: .whitespaces)
                    guard !row.isEmpty, row.contains("|") else { break }
                    rows.append(cells(row))
                    index += 1
                }
                blocks.append(.table(header: header, rows: rows))
                continue
            }

            paragraph.append(trimmed)
            index += 1
        }

        flush()
        return blocks
    }

    // MARK: - Fences

    private struct Fence {
        let indent: Int
        let character: Character
        let length: Int
        let language: String?

        init?(_ line: String) {
            let indent = leadingSpaces(line)
            guard indent <= 3 else { return nil }
            let rest = line.dropFirst(indent)
            guard let first = rest.first, first == "`" || first == "~" else { return nil }
            let run = rest.prefix { $0 == first }.count
            guard run >= 3 else { return nil }
            let info = rest.dropFirst(run).trimmingCharacters(in: .whitespaces)
            if first == "`", info.contains("`") { return nil }
            self.indent = indent
            self.character = first
            self.length = run
            let word = info.split(separator: " ").first.map { $0.lowercased() }
            self.language = (word?.isEmpty ?? true) ? nil : word
        }

        func isClosed(by line: String) -> Bool {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.count >= length else { return false }
            return trimmed.allSatisfy { $0 == character }
        }
    }

    // MARK: - Lists

    private struct ListMarker {
        let indent: Int
        let ordered: Bool
        let number: Int
        /// Column where the item's text begins.
        let contentColumn: Int
        let content: String

        init?(_ line: String) {
            let indent = leadingSpaces(line)
            let rest = Array(line.dropFirst(indent))
            guard let first = rest.first else { return nil }

            if "-*+".contains(first) {
                guard rest.count == 1 || rest[1] == " " else { return nil }
                self.indent = indent
                self.ordered = false
                self.number = 1
                self.contentColumn = indent + 2
                self.content = String(rest.dropFirst(2))
                return
            }

            var digits = 0
            while digits < rest.count, rest[digits].isNumber, digits < 9 { digits += 1 }
            guard digits > 0, digits < rest.count, rest[digits] == "." || rest[digits] == ")" else { return nil }
            guard digits + 1 == rest.count || rest[digits + 1] == " " else { return nil }
            self.indent = indent
            self.ordered = true
            self.number = Int(String(rest[0..<digits])) ?? 1
            self.contentColumn = indent + digits + 2
            self.content = String(rest.dropFirst(digits + 2))
        }
    }

    private static func parseList(_ lines: [String], from start: Int, first: ListMarker, depth: Int) -> (MDBlock, Int) {
        var items: [[MDBlock]] = []
        var index = start
        var marker = first

        while true {
            var itemLines = [marker.content]
            let contentColumn = marker.contentColumn
            index += 1
            var nextMarker: ListMarker?
            var ended = false

            while index < lines.count {
                let line = lines[index]
                if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    // A blank line keeps the item open only if what follows
                    // still belongs to this list.
                    var ahead = index + 1
                    while ahead < lines.count, lines[ahead].trimmingCharacters(in: .whitespaces).isEmpty { ahead += 1 }
                    guard ahead < lines.count else {
                        index = ahead
                        ended = true
                        break
                    }
                    let following = lines[ahead]
                    if leadingSpaces(following) >= min(contentColumn, first.indent + 2) {
                        itemLines.append("")
                        index += 1
                        continue
                    }
                    if let sibling = ListMarker(following), sibling.indent <= first.indent + 1, sibling.ordered == first.ordered {
                        index = ahead
                        nextMarker = sibling
                        break
                    }
                    ended = true
                    break
                }

                if let sibling = ListMarker(line), sibling.indent <= first.indent + 1 {
                    if sibling.ordered == first.ordered {
                        nextMarker = sibling
                    } else {
                        ended = true
                    }
                    break
                }

                if leadingSpaces(line) >= min(contentColumn, first.indent + 2) {
                    itemLines.append(dropIndent(line, upTo: contentColumn))
                    index += 1
                    continue
                }

                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if Fence(line) != nil || heading(trimmed) != nil || isRule(trimmed) || trimmed.hasPrefix(">") {
                    ended = true
                    break
                }

                // A wrapped line with no indent still belongs to the item.
                itemLines.append(trimmed)
                index += 1
            }

            items.append(parse(itemLines, depth: depth + 1))
            guard let next = nextMarker, !ended else { break }
            marker = next
        }

        return (.list(ordered: first.ordered, start: first.number, items: items), index)
    }

    // MARK: - Line helpers

    private static func heading(_ trimmed: String) -> MDBlock? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.hasPrefix(" ") else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") { text.removeLast() }
        return .heading(level: hashes, text: text.trimmingCharacters(in: .whitespaces))
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.contains(":") else { return false }
        return trimmed.allSatisfy { "-|: ".contains($0) }
    }

    private static func cells(_ row: String) -> [String] {
        var text = row
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") { text.removeLast() }
        return text.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func leadingSpaces(_ line: String) -> Int {
        var count = 0
        for character in line {
            if character == " " {
                count += 1
            } else if character == "\t" {
                count += 4
            } else {
                break
            }
        }
        return count
    }

    private static func dropIndent(_ line: String, upTo limit: Int) -> String {
        var removed = 0
        var result = Substring(line)
        while removed < limit, let first = result.first, first == " " || first == "\t" {
            removed += first == "\t" ? 4 : 1
            result = result.dropFirst()
        }
        return String(result)
    }
}
