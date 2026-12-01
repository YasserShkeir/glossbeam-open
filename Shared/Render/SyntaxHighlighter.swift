import SwiftUI

/// A small tokenizer that colours code well enough to read at a glance. It
/// knows comments, strings, numbers and keywords for the common languages and
/// falls back to a sensible generic pass for the rest.
enum SyntaxHighlighter {
    enum Kind {
        case keyword, string, comment, number, type, function, tag, added, removed
    }

    struct Palette {
        let plain, keyword, string, comment, number, type, function, tag, added, removed: Color

        static let dark = Palette(
            plain: Color(red: 0.91, green: 0.90, blue: 0.87),
            keyword: Color(red: 0.80, green: 0.64, blue: 1.00),
            string: Color(red: 0.66, green: 0.87, blue: 0.56),
            comment: Color(red: 0.47, green: 0.48, blue: 0.51),
            number: Color(red: 1.00, green: 0.77, blue: 0.42),
            type: Color(red: 0.50, green: 0.84, blue: 0.91),
            function: Color(red: 0.56, green: 0.72, blue: 1.00),
            tag: Color(red: 1.00, green: 0.62, blue: 0.48),
            added: Color(red: 0.36, green: 0.84, blue: 0.47),
            removed: Color(red: 1.00, green: 0.48, blue: 0.45))

        static let light = Palette(
            plain: Color(red: 0.14, green: 0.15, blue: 0.17),
            keyword: Color(red: 0.52, green: 0.22, blue: 0.82),
            string: Color(red: 0.13, green: 0.46, blue: 0.20),
            comment: Color(red: 0.54, green: 0.56, blue: 0.60),
            number: Color(red: 0.68, green: 0.40, blue: 0.00),
            type: Color(red: 0.00, green: 0.45, blue: 0.54),
            function: Color(red: 0.12, green: 0.37, blue: 0.82),
            tag: Color(red: 0.76, green: 0.25, blue: 0.05),
            added: Color(red: 0.12, green: 0.56, blue: 0.24),
            removed: Color(red: 0.77, green: 0.13, blue: 0.12))

        func color(_ kind: Kind) -> Color {
            switch kind {
            case .keyword: return keyword
            case .string: return string
            case .comment: return comment
            case .number: return number
            case .type: return type
            case .function: return function
            case .tag: return tag
            case .added: return added
            case .removed: return removed
            }
        }
    }

    private typealias Token = (range: Range<Int>, kind: Kind)

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 80
        return cache
    }()

    private final class Box {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    static func highlight(_ code: String, language: String?, dark: Bool) -> AttributedString {
        let key = "\(dark ? "d" : "l")|\(language ?? "")|\(code)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }

        let palette = dark ? Palette.dark : Palette.light
        let characters = Array(code)
        var result = AttributedString()

        // Very long blocks are shown plain: colouring them would cost more time than it is worth.
        let tokens: [Token] = characters.count > 24_000 ? [] : scan(characters, language: language?.lowercased())

        var cursor = 0
        func emit(_ range: Range<Int>, _ color: Color) {
            guard !range.isEmpty else { return }
            var piece = AttributedString(String(characters[range]))
            piece.foregroundColor = color
            result.append(piece)
        }
        for token in tokens where token.range.lowerBound >= cursor {
            emit(cursor..<token.range.lowerBound, palette.plain)
            emit(token.range, palette.color(token.kind))
            cursor = token.range.upperBound
        }
        emit(cursor..<characters.count, palette.plain)

        cache.setObject(Box(result), forKey: key)
        return result
    }

    // MARK: - Languages

    private struct Spec {
        var keywords: Set<String> = []
        var lineComments: [String] = []
        var blockComment: (open: String, close: String)?
        var backticks = false
        var tripleQuotes = false
        var caseInsensitive = false
        var capitalTypes = true
        var dollarNames = false
    }

    private static func words(_ list: String) -> Set<String> {
        Set(list.split(separator: " ").map(String.init))
    }

    private static let cComment = (open: "/*", close: "*/")

    private static let specs: [String: Spec] = {
        var table: [String: Spec] = [:]
        func add(_ names: String, _ spec: Spec) {
            for name in names.split(separator: " ") { table[String(name)] = spec }
        }

        add("swift", Spec(keywords: words("func let var if else guard return for in while switch case default break continue struct class enum protocol extension import init deinit self Self nil true false try catch throw throws rethrows async await actor some any where typealias static private public internal fileprivate open final override mutating lazy weak unowned defer do repeat as is inout associatedtype subscript convenience required indirect nonisolated"),
                          lineComments: ["//"], blockComment: cComment, tripleQuotes: true))
        add("javascript js jsx mjs cjs typescript ts tsx", Spec(keywords: words("function const let var if else return for of in while do switch case default break continue class extends new this super import export from as async await yield try catch finally throw typeof instanceof void delete null undefined true false interface type enum implements public private protected readonly static get set declare namespace abstract keyof satisfies"),
                                                               lineComments: ["//"], blockComment: cComment, backticks: true, dollarNames: true))
        add("python py", Spec(keywords: words("def class return if elif else for while in not and or is None True False import from as with try except finally raise lambda yield pass break continue global nonlocal assert async await del match case self"),
                              lineComments: ["#"], tripleQuotes: true))
        add("go golang", Spec(keywords: words("func package import var const type struct interface map chan go defer return if else for range switch case default break continue select fallthrough goto nil true false iota make new len cap append"),
                              lineComments: ["//"], blockComment: cComment, backticks: true))
        add("rust rs", Spec(keywords: words("fn let mut const static struct enum trait impl for in while loop if else match return break continue use mod pub crate self Self super as where async await move ref dyn unsafe extern type true false Some None Ok Err"),
                            lineComments: ["//"], blockComment: cComment))
        add("java", Spec(keywords: words("class interface enum extends implements public private protected static final abstract void int long double float boolean char byte short new return if else for while do switch case default break continue try catch finally throw throws import package this super null true false instanceof synchronized volatile transient var record sealed permits"),
                         lineComments: ["//"], blockComment: cComment))
        add("kotlin kt", Spec(keywords: words("fun val var class object interface enum data sealed open abstract override private public protected internal return if else when for while do break continue try catch finally throw import package this super null true false is in as by lazy suspend companion init constructor typealias inline"),
                              lineComments: ["//"], blockComment: cComment, tripleQuotes: true))
        add("c h cpp c++ cc hpp cxx objc objective-c m mm", Spec(keywords: words("int long short char float double void unsigned signed const static extern struct union enum typedef return if else for while do switch case default break continue goto sizeof class public private protected virtual override template typename namespace using new delete this nullptr NULL true false auto inline constexpr noexcept try catch throw include define ifdef ifndef endif pragma bool"),
                                                                 lineComments: ["//"], blockComment: cComment))
        add("csharp cs c#", Spec(keywords: words("class struct interface enum namespace using public private protected internal static readonly const void int long double float bool string char object var new return if else for foreach in while do switch case default break continue try catch finally throw this base null true false async await is as override virtual abstract sealed partial get set record"),
                                 lineComments: ["//"], blockComment: cComment))
        add("php", Spec(keywords: words("function class interface trait extends implements public private protected static final abstract return if else elseif for foreach as while do switch case default break continue try catch finally throw new use namespace echo print null true false array fn match readonly"),
                        lineComments: ["//", "#"], blockComment: cComment, dollarNames: true))
        add("ruby rb", Spec(keywords: words("def class module end if elsif else unless while until for in do return yield begin rescue ensure raise require require_relative include extend attr_accessor attr_reader attr_writer self nil true false and or not then case when super lambda proc puts"),
                            lineComments: ["#"]))
        add("sh bash zsh shell console fish", Spec(keywords: words("if then else elif fi for in do done while until case esac function return exit export local readonly source alias unset set echo cd sudo"),
                                                   lineComments: ["#"], backticks: true, capitalTypes: false, dollarNames: true))
        add("sql postgres postgresql mysql sqlite plsql", Spec(keywords: words("select from where and or not in is null as join left right inner outer full cross on group by order having limit offset insert into values update set delete create table alter drop index view primary key foreign references unique default constraint distinct union all case when then else end with returning exists between like asc desc count sum avg min max true false begin commit rollback"),
                                                               lineComments: ["--"], blockComment: cComment, caseInsensitive: true, capitalTypes: false))
        add("dart", Spec(keywords: words("class extends implements with mixin enum abstract final const var void int double bool String dynamic return if else for in while do switch case default break continue try catch finally throw new this super null true false async await import export library part static late required factory get set"),
                         lineComments: ["//"], blockComment: cComment, tripleQuotes: true, dollarNames: true))
        add("scala", Spec(keywords: words("def val var class object trait extends with case match if else for yield while do return import package new this super null true false implicit lazy override private protected sealed final abstract type given using"),
                          lineComments: ["//"], blockComment: cComment, tripleQuotes: true))
        add("lua", Spec(keywords: words("local function end if then else elseif for in do while repeat until return break nil true false and or not"),
                        lineComments: ["--"]))
        add("r", Spec(keywords: words("function if else for in while repeat break next return TRUE FALSE NULL NA library require"),
                      lineComments: ["#"], capitalTypes: false))
        add("yaml yml toml ini conf dockerfile makefile make env properties", Spec(keywords: words("true false null yes no on off FROM RUN CMD COPY ADD ENV EXPOSE ENTRYPOINT WORKDIR ARG USER VOLUME LABEL"),
                                                                                   lineComments: ["#"], capitalTypes: false))
        return table
    }()

    private static let generic = Spec(
        keywords: words("if else for while return function func def class struct enum import from const let var true false null nil None True False new try catch throw async await public private static void"),
        lineComments: ["//"], blockComment: cComment, backticks: true)

    private static func scan(_ characters: [Character], language: String?) -> [Token] {
        switch language {
        case "json", "jsonc", "json5":
            return scanJSON(characters)
        case "html", "xml", "svg", "vue", "svelte", "xhtml", "plist", "jsp", "erb":
            return scanMarkup(characters)
        case "css", "scss", "less", "sass":
            return scanCSS(characters)
        case "diff", "patch":
            return scanDiff(characters)
        case "text", "txt", "plaintext", "plain", "output", "log":
            return []
        default:
            return scanCode(characters, spec: language.flatMap { specs[$0] } ?? generic)
        }
    }

    // MARK: - Scanners

    private static func matches(_ characters: [Character], at index: Int, _ text: String) -> Bool {
        var offset = index
        for character in text {
            guard offset < characters.count, characters[offset] == character else { return false }
            offset += 1
        }
        return true
    }

    private static func lineEnd(_ characters: [Character], from index: Int) -> Int {
        var end = index
        while end < characters.count, characters[end] != "\n" { end += 1 }
        return end
    }

    private static func isWord(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }

    /// The end of a quoted string that starts at `index`.
    private static func stringEnd(_ characters: [Character], from index: Int, quote: Character, multiline: Bool) -> Int {
        var cursor = index + 1
        while cursor < characters.count {
            let character = characters[cursor]
            if character == "\\" {
                cursor += 2
                continue
            }
            if character == quote { return cursor + 1 }
            if character == "\n", !multiline { return cursor }
            cursor += 1
        }
        return characters.count
    }

    private static func scanCode(_ characters: [Character], spec: Spec) -> [Token] {
        var tokens: [Token] = []
        var index = 0
        let count = characters.count

        while index < count {
            let character = characters[index]

            if let block = spec.blockComment, matches(characters, at: index, block.open) {
                var end = index + block.open.count
                while end < count, !matches(characters, at: end, block.close) { end += 1 }
                end = min(count, end + block.close.count)
                tokens.append((index..<end, .comment))
                index = end
                continue
            }

            if spec.lineComments.contains(where: { matches(characters, at: index, $0) }) {
                // "#" only opens a comment at the start of a word, so "$#" and "a#b" survive.
                let isHash = character == "#"
                if !isHash || index == 0 || !isWord(characters[index - 1]) && characters[index - 1] != "$" {
                    let end = lineEnd(characters, from: index)
                    tokens.append((index..<end, .comment))
                    index = end
                    continue
                }
            }

            if character == "\"" || character == "'" || (character == "`" && spec.backticks) {
                let triple = String(repeating: String(character), count: 3)
                if spec.tripleQuotes, character != "`", matches(characters, at: index, triple) {
                    var end = index + 3
                    while end < count, !matches(characters, at: end, triple) { end += 1 }
                    end = min(count, end + 3)
                    tokens.append((index..<end, .string))
                    index = end
                    continue
                }
                // An apostrophe inside a word ("don't") is not a string.
                if character == "'", index > 0, characters[index - 1].isLetter {
                    index += 1
                    continue
                }
                let end = stringEnd(characters, from: index, quote: character, multiline: character == "`")
                tokens.append((index..<end, .string))
                index = end
                continue
            }

            if character.isNumber, index == 0 || !isWord(characters[index - 1]) {
                var end = index + 1
                while end < count, characters[end].isNumber || characters[end].isLetter || characters[end] == "." || characters[end] == "_" {
                    if characters[end] == ".", end + 1 < count, !characters[end + 1].isNumber { break }
                    end += 1
                }
                tokens.append((index..<end, .number))
                index = end
                continue
            }

            if character == "@", index + 1 < count, characters[index + 1].isLetter {
                var end = index + 1
                while end < count, isWord(characters[end]) { end += 1 }
                tokens.append((index..<end, .keyword))
                index = end
                continue
            }

            if character.isLetter || character == "_" || (character == "$" && spec.dollarNames) {
                var end = index + 1
                while end < count, isWord(characters[end]) { end += 1 }
                let word = String(characters[index..<end])
                let lookup = spec.caseInsensitive ? word.lowercased() : word
                if spec.keywords.contains(lookup) {
                    tokens.append((index..<end, .keyword))
                } else if character == "$" {
                    tokens.append((index..<end, .type))
                } else {
                    var next = end
                    while next < count, characters[next] == " " { next += 1 }
                    if next < count, characters[next] == "(" {
                        tokens.append((index..<end, .function))
                    } else if spec.capitalTypes, character.isUppercase, word.count > 1 {
                        tokens.append((index..<end, .type))
                    }
                }
                index = end
                continue
            }

            index += 1
        }
        return tokens
    }

    private static func scanJSON(_ characters: [Character]) -> [Token] {
        var tokens: [Token] = []
        var index = 0
        let count = characters.count
        while index < count {
            let character = characters[index]
            if character == "\"" {
                let end = stringEnd(characters, from: index, quote: "\"", multiline: false)
                var next = end
                while next < count, characters[next] == " " { next += 1 }
                let isKey = next < count && characters[next] == ":"
                tokens.append((index..<end, isKey ? .type : .string))
                index = end
            } else if character.isNumber || (character == "-" && index + 1 < count && characters[index + 1].isNumber) {
                var end = index + 1
                while end < count, characters[end].isNumber || ".eE+-".contains(characters[end]) { end += 1 }
                tokens.append((index..<end, .number))
                index = end
            } else if character.isLetter {
                var end = index + 1
                while end < count, characters[end].isLetter { end += 1 }
                if ["true", "false", "null"].contains(String(characters[index..<end])) {
                    tokens.append((index..<end, .keyword))
                }
                index = end
            } else if matches(characters, at: index, "//") {
                let end = lineEnd(characters, from: index)
                tokens.append((index..<end, .comment))
                index = end
            } else {
                index += 1
            }
        }
        return tokens
    }

    private static func scanMarkup(_ characters: [Character]) -> [Token] {
        var tokens: [Token] = []
        var index = 0
        let count = characters.count
        while index < count {
            if matches(characters, at: index, "<!--") {
                var end = index + 4
                while end < count, !matches(characters, at: end, "-->") { end += 1 }
                end = min(count, end + 3)
                tokens.append((index..<end, .comment))
                index = end
                continue
            }
            guard characters[index] == "<" else {
                index += 1
                continue
            }
            // Inside a tag: name, then attributes and their quoted values.
            var cursor = index + 1
            if cursor < count, characters[cursor] == "/" || characters[cursor] == "!" || characters[cursor] == "?" { cursor += 1 }
            let nameStart = cursor
            while cursor < count, isWord(characters[cursor]) || characters[cursor] == "-" || characters[cursor] == ":" { cursor += 1 }
            if cursor > nameStart { tokens.append((nameStart..<cursor, .tag)) }
            while cursor < count, characters[cursor] != ">" {
                let character = characters[cursor]
                if character == "\"" || character == "'" {
                    let end = stringEnd(characters, from: cursor, quote: character, multiline: true)
                    tokens.append((cursor..<end, .string))
                    cursor = end
                } else if character.isLetter {
                    var end = cursor + 1
                    while end < count, isWord(characters[end]) || characters[end] == "-" || characters[end] == ":" { end += 1 }
                    tokens.append((cursor..<end, .type))
                    cursor = end
                } else {
                    cursor += 1
                }
            }
            index = min(count, cursor + 1)
        }
        return tokens
    }

    private static func scanCSS(_ characters: [Character]) -> [Token] {
        var tokens: [Token] = []
        var index = 0
        var depth = 0
        let count = characters.count
        while index < count {
            let character = characters[index]
            if matches(characters, at: index, "/*") {
                var end = index + 2
                while end < count, !matches(characters, at: end, "*/") { end += 1 }
                end = min(count, end + 2)
                tokens.append((index..<end, .comment))
                index = end
            } else if character == "{" {
                depth += 1
                index += 1
            } else if character == "}" {
                depth = max(0, depth - 1)
                index += 1
            } else if character == "\"" || character == "'" {
                let end = stringEnd(characters, from: index, quote: character, multiline: false)
                tokens.append((index..<end, .string))
                index = end
            } else if character == "@" {
                var end = index + 1
                while end < count, isWord(characters[end]) || characters[end] == "-" { end += 1 }
                tokens.append((index..<end, .keyword))
                index = end
            } else if character == "#" || (character.isNumber && (index == 0 || !isWord(characters[index - 1]))) {
                var end = index + 1
                while end < count, isWord(characters[end]) || characters[end] == "." || characters[end] == "%" { end += 1 }
                if depth > 0 || character != "#" { tokens.append((index..<end, .number)) }
                index = end
            } else if character.isLetter || character == "-" {
                var end = index + 1
                while end < count, isWord(characters[end]) || characters[end] == "-" { end += 1 }
                var next = end
                while next < count, characters[next] == " " { next += 1 }
                if depth > 0, next < count, characters[next] == ":" {
                    tokens.append((index..<end, .type))
                } else if depth == 0 {
                    tokens.append((index..<end, .tag))
                }
                index = end
            } else {
                index += 1
            }
        }
        return tokens
    }

    private static func scanDiff(_ characters: [Character]) -> [Token] {
        var tokens: [Token] = []
        var index = 0
        while index < characters.count {
            let end = lineEnd(characters, from: index)
            if end > index {
                switch characters[index] {
                case "+": tokens.append((index..<end, .added))
                case "-": tokens.append((index..<end, .removed))
                case "@": tokens.append((index..<end, .keyword))
                default: break
                }
            }
            index = end + 1
        }
        return tokens
    }
}
