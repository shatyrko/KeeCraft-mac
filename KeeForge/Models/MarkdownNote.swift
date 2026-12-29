import Foundation

/// A secure note as the paragraphs its editor shows, read from and written to Markdown.
///
/// Every line is a paragraph of its own, blank ones included, so a note written before the editor
/// knew Markdown keeps its lines. A paragraph nobody touched is written back as it was read, and
/// text that only looks like Markdown is escaped only where it would read as formatting.
struct MarkdownNote: Equatable {
    struct Style: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let bold = Style(rawValue: 1)
        static let italic = Style(rawValue: 2)
        static let strikethrough = Style(rawValue: 4)
        /// Markdown has no underline; `<u>` is the HTML it allows.
        static let underline = Style(rawValue: 8)
        static let code = Style(rawValue: 16)
    }

    struct Run: Hashable, Sendable {
        var text: String
        var style: Style = []
        var link: String?
    }

    enum Kind: Hashable, Sendable {
        case body
        case heading(Int)
        case bullet
        case numbered
        case check(Bool)
        case quote(Int)
        /// A line of a fenced block; `info` is the fence's language.
        case code(info: String)
        case rule
        case table(Table)

        var isList: Bool {
            switch self {
            case .bullet, .numbered, .check: true
            default: false
            }
        }
    }

    enum Alignment: Hashable, Sendable { case none, left, center, right }

    struct Table: Hashable, Sendable {
        var alignments: [Alignment]
        /// The header first. Every row has a cell per column.
        var rows: [[[Run]]]
        var columnCount: Int { alignments.count }
    }

    struct Block: Hashable, Sendable {
        var kind: Kind = .body
        /// How deep a list item is nested; 0 elsewhere.
        var level = 0
        var runs: [Run] = []

        var text: String { runs.map(\.text).joined() }
    }

    var blocks: [Block]
    /// The Markdown the note was read from.
    private var source: String?
    private var sourceBlocks: [Block] = []
    /// How the source spelled a paragraph's text, so an untouched one is not respelled.
    private var spellings: [[Run]: String] = [:]

    static func == (left: MarkdownNote, right: MarkdownNote) -> Bool { left.blocks == right.blocks }

    init(blocks: [Block]) { self.blocks = blocks }

    // MARK: - Reading

    init(markdown: String) {
        let text = markdown.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")
        var blocks: [Block] = []
        var spellings: [[Run]: String] = [:]
        /// The indents of the list items the next one may nest in.
        var indents: [Int] = []
        func inline(_ text: String) -> [Run] {
            let runs = Self.runs(in: text)
            if spellings[runs] == nil { spellings[runs] = text }
            return runs
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            if let fence = Self.fence(opening: line),
               let end = lines[index...].firstIndex(where: { Self.closes($0, fence: fence.marker) }) {
                let content = lines[index..<end]
                // An empty block still shows a line to type in.
                for code in content.isEmpty ? [""] : Array(content) {
                    blocks.append(Block(kind: .code(info: fence.info), runs: code.isEmpty ? [] : [Run(text: code)]))
                }
                index = end + 1
                indents = []
                continue
            }
            if index < lines.count, line.contains("|"), let alignments = Self.tableDelimiter(lines[index]),
               Self.cells(in: line).count == alignments.count {
                var rows = [Self.cells(in: line)]
                index += 1
                while index < lines.count, lines[index].contains("|"), Self.isBlank(lines[index]) == false {
                    rows.append(Self.cells(in: lines[index]))
                    index += 1
                }
                let table = Table(alignments: alignments, rows: rows.map { row in
                    alignments.indices.map { row.indices.contains($0) ? Self.runs(in: row[$0]) : [] }
                })
                blocks.append(Block(kind: .table(table)))
                indents = []
                continue
            }
            if let item = Self.listItem(line) {
                while let last = indents.last, item.indent <= last { indents.removeLast() }
                let level = indents.count
                indents.append(item.indent)
                blocks.append(Block(kind: item.kind, level: level, runs: inline(item.text)))
                continue
            }
            if Self.isBlank(line) == false { indents = [] }
            if Self.isRule(line) {
                blocks.append(Block(kind: .rule))
            } else if let heading = Self.heading(line) {
                blocks.append(Block(kind: .heading(heading.level), runs: inline(heading.text)))
            } else if let quote = Self.quote(line) {
                blocks.append(Block(kind: .quote(quote.level), runs: inline(quote.text)))
            } else {
                blocks.append(Block(runs: inline(line)))
            }
        }
        self.blocks = blocks
        source = markdown
        sourceBlocks = blocks
        self.spellings = spellings
    }

    // MARK: Lines

    private static func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }

    private static func fence(opening line: String) -> (marker: String, info: String)? {
        for mark: Character in ["`", "~"] {
            let marker = String(line.prefix { $0 == mark })
            guard marker.count >= 3 else { continue }
            let info = line.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            return info.contains(mark) ? nil : (marker, info)
        }
        return nil
    }

    private static func closes(_ line: String, fence: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces)
        return line.count >= fence.count && line.allSatisfy { $0 == fence.first }
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0.isWhitespace == false }
        guard marks.count >= 3, let first = marks.first, "-*_".contains(first) else { return false }
        return marks.allSatisfy { $0 == first } && line.first?.isWhitespace == false
    }

    private static func heading(_ line: String) -> (level: Int, text: String)? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.first == " " else { return nil }
        return (level, String(rest.dropFirst()))
    }

    private static func quote(_ line: String) -> (level: Int, text: String)? {
        var rest = Substring(line)
        var level = 0
        while rest.first == ">" {
            level += 1
            rest = rest.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
        }
        return level == 0 ? nil : (level, String(rest))
    }

    private static func listItem(_ line: String) -> (kind: Kind, indent: Int, text: String)? {
        let blank = line.prefix { $0 == " " || $0 == "\t" }
        let indent = blank.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
        var rest = line.dropFirst(blank.count)
        guard let mark = rest.first, isRule(String(rest)) == false else { return nil }
        if "-*+".contains(mark) {
            rest = rest.dropFirst()
            guard rest.first == " " else { return nil }
            rest = rest.dropFirst()
            for (box, isDone) in [("[ ]", false), ("[x]", true), ("[X]", true)] where rest.hasPrefix(box) {
                let text = rest.dropFirst(3)
                if text.isEmpty { return (.check(isDone), indent, "") }
                if text.first == " " { return (.check(isDone), indent, String(text.dropFirst())) }
            }
            return (.bullet, indent, String(rest))
        }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard (1...9).contains(digits.count) else { return nil }
        rest = rest.dropFirst(digits.count)
        guard rest.first == "." || rest.first == ")" else { return nil }
        rest = rest.dropFirst()
        guard rest.first == " " else { return nil }
        // Numbers are counted anew, so a line that starts elsewhere, like "2024. A good year", stays text.
        guard let number = Int(digits), number <= 99 else { return nil }
        return (.numbered, indent, String(rest.dropFirst()))
    }

    private static func tableDelimiter(_ line: String) -> [Alignment]? {
        guard line.contains("-"), line.contains("|"), line.allSatisfy({ "|:- \t".contains($0) }) else { return nil }
        var alignments: [Alignment] = []
        for cell in cells(in: line) {
            let dashes = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard dashes.isEmpty == false, dashes.allSatisfy({ $0 == "-" }) else { return nil }
            let alignment: Alignment = switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): .center
            case (true, false): .left
            case (false, true): .right
            case (false, false): .none
            }
            alignments.append(alignment)
        }
        return alignments.isEmpty ? nil : alignments
    }

    private static func cells(in line: String) -> [String] {
        var line = Substring(line.trimmingCharacters(in: .whitespaces))
        if line.first == "|" { line = line.dropFirst() }
        var cells: [String] = []
        var cell = ""
        var isEscaped = false
        for character in line {
            if character == "|", isEscaped {
                cell.removeLast()
                cell.append("|")
            } else if character == "|" {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
            isEscaped = character == "\\" && isEscaped == false
        }
        if isBlank(cell) == false { cells.append(cell.trimmingCharacters(in: .whitespaces)) }
        return cells
    }

    // MARK: Text

    /// The characters a backslash is dropped from; elsewhere it is part of the text, as in a path.
    private static let escapable = Set<Character>("\\*_~`[]<")
    /// Those a backslash is dropped from at the start of a line only.
    private static let escapableAtStart = Set<Character>("#->+|")

    static func runs(in text: String) -> [Run] {
        let characters = Array(text)
        var runs: [Run] = []
        var start = 0
        if characters.count > 1, characters[0] == "\\", escapableAtStart.contains(characters[1]) {
            append(String(characters[1]), [], nil, to: &runs)
            start = 2
        } else if let dot = escapedNumberDot(characters) {
            append(String(characters[..<dot]) + ".", [], nil, to: &runs)
            start = dot + 2
        }
        parse(characters, start..<characters.count, [], nil, into: &runs)
        return runs
    }

    /// Where the backslash of "1\. Not a list" is.
    private static func escapedNumberDot(_ characters: [Character]) -> Int? {
        let digits = characters.prefix { $0.isASCII && $0.isNumber }.count
        guard digits > 0, characters.count > digits + 1, characters[digits] == "\\", characters[digits + 1] == "." else { return nil }
        return digits
    }

    private static func append(_ text: String, _ style: Style, _ link: String?, to runs: inout [Run]) {
        guard text.isEmpty == false else { return }
        if let last = runs.last, last.style == style, last.link == link {
            runs[runs.count - 1].text += text
        } else {
            runs.append(Run(text: text, style: style, link: link))
        }
    }

    private static func parse(_ characters: [Character], _ range: Range<Int>, _ style: Style, _ link: String?,
                              into runs: inout [Run]) {
        var index = range.lowerBound
        var plain = ""
        func flush() {
            append(plain, style, link, to: &runs)
            plain = ""
        }
        while index < range.upperBound {
            let character = characters[index]
            switch character {
            case "\\" where index + 1 < range.upperBound && escapable.contains(characters[index + 1]):
                plain.append(characters[index + 1])
                index += 2
                continue
            case "`":
                let length = runLength(characters, index, range.upperBound)
                if let end = closingBackticks(characters, index + length..<range.upperBound, length: length) {
                    flush()
                    var code = characters[index + length..<end]
                    if code.count > 2, code.first == " ", code.last == " ", code.contains(where: { $0 != " " }) {
                        code = code.dropFirst().dropLast()
                    }
                    append(String(code), style.union(.code), link, to: &runs)
                    index = end + length
                } else {
                    plain += String(repeating: "`", count: length)
                    index += length
                }
                continue
            case "!" where index + 1 < range.upperBound && characters[index + 1] == "[":
                // A picture stays the text it is.
                if let target = linkTarget(characters, index + 1, range.upperBound) {
                    plain += String(characters[index..<target.end])
                    index = target.end
                    continue
                }
            case "[" where link == nil:
                if let target = linkTarget(characters, index, range.upperBound), target.label.isEmpty == false {
                    flush()
                    parse(characters, target.label, style, target.url, into: &runs)
                    index = target.end
                    continue
                }
            case "<" where style.contains(.underline) == false:
                if matches("<u>", characters, index, range.upperBound),
                   let end = (index + 3..<range.upperBound).first(where: { matches("</u>", characters, $0, range.upperBound) }),
                   end > index + 3 {
                    flush()
                    parse(characters, index + 3..<end, style.union(.underline), link, into: &runs)
                    index = end + 4
                    continue
                }
            case "*", "_", "~":
                let length = runLength(characters, index, range.upperBound)
                if let span = emphasis(characters, index, length, range) {
                    flush()
                    parse(characters, index + span.length..<span.end, style.union(span.style), link, into: &runs)
                    index = span.end + span.length
                } else {
                    plain += String(repeating: character, count: length)
                    index += length
                }
                continue
            default: break
            }
            plain.append(character)
            index += 1
        }
        flush()
    }

    private static func runLength(_ characters: [Character], _ index: Int, _ limit: Int) -> Int {
        var end = index
        while end < limit, characters[end] == characters[index] { end += 1 }
        return end - index
    }

    private static func matches(_ tag: String, _ characters: [Character], _ index: Int, _ limit: Int) -> Bool {
        index + tag.count <= limit && String(characters[index..<index + tag.count]) == tag
    }

    private static func closingBackticks(_ characters: [Character], _ range: Range<Int>, length: Int) -> Int? {
        var index = range.lowerBound
        while index < range.upperBound {
            guard characters[index] == "`" else { index += 1; continue }
            let run = runLength(characters, index, range.upperBound)
            if run == length, index > range.lowerBound { return index }
            index += run
        }
        return nil
    }

    /// `[label](url)` from its opening bracket.
    private static func linkTarget(_ characters: [Character], _ start: Int,
                                   _ limit: Int) -> (label: Range<Int>, url: String, end: Int)? {
        var depth = 0
        var index = start
        while index < limit {
            switch characters[index] {
            case "\\": index += 1
            case "[": depth += 1
            case "]": depth -= 1
            default: break
            }
            if depth == 0 { break }
            index += 1
        }
        guard index + 1 < limit, characters[index] == "]", characters[index + 1] == "(" else { return nil }
        var parentheses = 1
        var end = index + 2
        while end < limit {
            if characters[end].isWhitespace { return nil }
            if characters[end] == "(" { parentheses += 1 }
            if characters[end] == ")" { parentheses -= 1 }
            if parentheses == 0 { break }
            end += 1
        }
        guard end < limit, end > index + 2 else { return nil }
        return (start + 1..<index, String(characters[index + 2..<end]), end + 1)
    }

    /// The emphasis the marks at `index` open, if marks further on close it.
    private static func emphasis(_ characters: [Character], _ index: Int, _ length: Int,
                                 _ range: Range<Int>) -> (length: Int, style: Style, end: Int)? {
        let mark = characters[index]
        let inner = index + length
        guard inner < range.upperBound, characters[inner].isWhitespace == false else { return nil }
        // An underscore inside a word is part of it.
        if mark == "_", index > 0, isWord(characters[index - 1]) { return nil }
        if mark == "~" {
            guard length == 2 else { return nil }
            return closing(characters, index, 2, range).map { (2, .strikethrough, $0) }
        }
        switch length {
        case 1: return closing(characters, index, 1, range).map { (1, .italic, $0) }
        case 2: return closing(characters, index, 2, range).map { (2, .bold, $0) }
        case 3:
            // Marks closed one style at a time: the first to close is the inner one.
            let single = closing(characters, index, 1, range, from: inner)
            let double = closing(characters, index, 2, range, from: inner)
            if let single, let double, single != double {
                return single > double ? (1, .italic, single) : (2, .bold, double)
            }
            return double.map { (2, .bold, $0) }
        default: return nil
        }
    }

    private static func closing(_ characters: [Character], _ open: Int, _ length: Int, _ range: Range<Int>,
                                from start: Int? = nil) -> Int? {
        let mark = characters[open]
        var index = start ?? open + length
        /// Whether a style of the other length opened inside and has not closed.
        var other = false
        while index < range.upperBound {
            if characters[index] == "\\", index + 1 < range.upperBound, escapable.contains(characters[index + 1]) {
                index += 2
                continue
            }
            if characters[index] == "`" {
                let run = runLength(characters, index, range.upperBound)
                index = closingBackticks(characters, index + run..<range.upperBound, length: run).map { $0 + run } ?? index + run
                continue
            }
            guard characters[index] == mark else { index += 1; continue }
            let run = runLength(characters, index, range.upperBound)
            let after = index + run
            let canClose = characters[index - 1].isWhitespace == false
                && (mark != "_" || after >= characters.count || isWord(characters[after]) == false)
            if canClose, run == length || run == 3 || (length == 1 && run == 1) {
                if run == length || mark == "~" { return index }
                // Three marks close both styles, the inner one first.
                return start != nil ? (length == 2 ? index + 1 : index) : (other || length == 2 ? after - length : index)
            }
            if run != length { other.toggle() }
            index = after
        }
        return nil
    }

    private static func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    // MARK: - Writing

    var markdown: String {
        if let source, blocks == sourceBlocks { return source }
        var lines: [String] = []
        /// The width of each open list level's marker, which its nested items are indented by.
        var widths: [Int] = []
        var numbers: [Int] = []
        var index = 0
        while index < blocks.count {
            let block = blocks[index]
            // A line with a bar right after a table would read as its next row.
            if index > 0, case .table = blocks[index - 1].kind {
                if case .table = block.kind { lines.append("") } else if block.text.contains("|") { lines.append("") }
            }
            index += 1
            if block.kind.isList {
                let level = min(block.level, widths.count)
                widths.removeLast(widths.count - level)
                if numbers.count > level + 1 { numbers.removeLast(numbers.count - level - 1) }
                while numbers.count <= level { numbers.append(0) }
                let marker: String
                switch block.kind {
                case .numbered:
                    numbers[level] += 1
                    marker = "\(numbers[level]). "
                case .check(let isDone):
                    numbers[level] = 0
                    marker = isDone ? "- [x] " : "- [ ] "
                default:
                    numbers[level] = 0
                    marker = "- "
                }
                let item = marker + text(block.runs)
                // "- ---" is a rule; the other marks make no rules with it.
                lines.append(String(repeating: " ", count: widths.reduce(0, +)) + (Self.isRule(item) ? "+" + item.dropFirst() : item))
                if case .numbered = block.kind { widths.append(marker.count) } else { widths.append(2) }
                continue
            }
            widths = []
            numbers = []
            switch block.kind {
            case .heading(let level): lines.append(String(repeating: "#", count: level) + " " + text(block.runs))
            case .quote(let level):
                let text = text(block.runs)
                lines.append(String(repeating: ">", count: level) + (text.hasPrefix(">") ? " \\" : " ") + text)
            case .rule: lines.append("---")
            case .table(let table): lines += Self.lines(of: table)
            case .code(let info):
                var content = [block.text]
                while index < blocks.count, blocks[index].kind == block.kind {
                    content.append(blocks[index].text)
                    index += 1
                }
                let longest = content.flatMap { $0.split(whereSeparator: { $0 != "`" }) }.map(\.count).max() ?? 0
                let fence = String(repeating: "`", count: max(3, longest + 1))
                lines += [fence + info] + content + [fence]
            default: lines.append(line(of: block, after: lines.last))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func text(_ runs: [Run]) -> String {
        spellings[runs] ?? Self.inlineMarkdown(runs)
    }

    /// A body line, escaped if it would read as something else.
    private func line(of block: Block, after previous: String?) -> String {
        let line = text(block.runs)
        let endsTableHeader = previous?.contains("|") == true && Self.tableDelimiter(line) != nil
        guard endsTableHeader || Self.listItem(line) != nil || Self.isRule(line) || Self.heading(line) != nil || Self.quote(line) != nil
            || Self.fence(opening: line) != nil else { return line }
        let blank = line.prefix { $0 == " " || $0 == "\t" }
        let rest = line.dropFirst(blank.count)
        let digits = rest.prefix { $0.isNumber }
        guard blank.isEmpty else {
            // An escape works at the start of a line only; a no-break space keeps the indent's look.
            return String(repeating: "\u{00A0}", count: blank.count) + rest
        }
        return digits.isEmpty ? "\\" + rest : digits + "\\" + rest.dropFirst(digits.count)
    }

    private static func lines(of table: Table) -> [String] {
        func row(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        var lines = table.rows.map { cells in
            row(cells.map { inlineMarkdown($0).replacingOccurrences(of: "|", with: "\\|") })
        }
        lines.insert(row(table.alignments.map {
            switch $0 {
            case .none: "---"
            case .left: ":--"
            case .center: ":-:"
            case .right: "--:"
            }
        }), at: min(1, lines.count))
        return lines
    }

    /// Equally long styles nest in this order; the second one nests what the first cannot.
    private static let nestings: [[Style]] = [
        [.underline, .strikethrough, .bold, .italic], [.underline, .strikethrough, .italic, .bold],
    ]

    static func inlineMarkdown(_ runs: [Run]) -> String {
        // Styles Markdown cannot spell where they meet are given up one by one; the text never is.
        for lost in [[], .italic, [.italic, .strikethrough], [.italic, .strikethrough, .bold]] as [Style] {
            let runs = trimmed(runs.map { Run(text: $0.text, style: $0.style.subtracting(lost), link: $0.link) })
            // The text itself first: most needs no escapes, and other apps show them.
            for escapes in [false, true] {
                for nesting in nestings {
                    let markdown = markdown(runs, nesting: nesting, escapes: escapes)
                    if self.runs(in: markdown) == runs { return markdown }
                }
            }
        }
        return markdown([Run(text: runs.map(\.text).joined())], nesting: nestings[0], escapes: true)
    }

    /// Emphasis cannot start or end with a space, so spaces at a style's ends lose it.
    private static func trimmed(_ runs: [Run]) -> [Run] {
        var characters = runs.flatMap { run in run.text.map { (character: $0, style: run.style, link: run.link) } }
        /// A space in a code span is no space to the marks around it.
        func isBare(_ index: Int) -> Bool {
            characters[index].character.isWhitespace && characters[index].style.contains(.code) == false
        }
        for style in [Style.bold, .italic, .strikethrough] {
            var index = 0
            while index < characters.count {
                guard characters[index].style.contains(style) else { index += 1; continue }
                var end = index
                while end < characters.count, characters[end].style.contains(style) { end += 1 }
                var (first, last) = (index, end - 1)
                while first <= last, isBare(first) {
                    characters[first].style.remove(style)
                    first += 1
                }
                while last > first, isBare(last) {
                    characters[last].style.remove(style)
                    last -= 1
                }
                index = end
            }
        }
        var result: [Run] = []
        for item in characters { append(String(item.character), item.style, item.link, to: &result) }
        return result
    }

    private static func markdown(_ runs: [Run], nesting: [Style], escapes: Bool) -> String {
        var result = ""
        var open: [(style: Style, link: String?)] = []
        func close(downTo count: Int) {
            while open.count > count {
                let last = open.removeLast()
                if let link = last.link { result += "](\(link))" } else { result += mark(last.style, isClosing: true) }
            }
        }
        for (index, run) in runs.enumerated() {
            /// How many runs from this one on keep the mark: the longest-lived goes outermost.
            func life(_ item: (style: Style, link: String?)) -> Int {
                runs[index...].prefix { item.link == nil ? $0.style.contains(item.style) : $0.link == item.link }.count
            }
            let shared = open.prefix { life($0) > 0 }.count
            close(downTo: shared)
            var wanted: [(style: Style, link: String?)] = run.link.map { [(Style(), Optional($0))] } ?? []
            wanted += nesting.filter { run.style.contains($0) }.map { ($0, nil) }
            wanted.removeAll { item in open.contains { $0.style == item.style && $0.link == item.link } }
            let lives = wanted.map(life)
            for position in wanted.indices.sorted(by: { lives[$0] == lives[$1] ? $0 < $1 : lives[$0] > lives[$1] }) {
                let item = wanted[position]
                result += item.link == nil ? mark(item.style, isClosing: false) : "["
                open.append(item)
            }
            if run.style.contains(.code) {
                let longest = run.text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
                let fence = String(repeating: "`", count: longest + 1)
                let pads = run.text.hasPrefix("`") || run.text.hasSuffix("`")
                    || (run.text.count > 2 && run.text.hasPrefix(" ") && run.text.hasSuffix(" ") && isBlank(run.text) == false)
                result += fence + (pads ? " \(run.text) " : run.text) + fence
            } else {
                result += escapes ? run.text.map { escapable.contains($0) ? "\\\($0)" : String($0) }.joined() : run.text
            }
        }
        close(downTo: 0)
        return result
    }

    private static func mark(_ style: Style, isClosing: Bool) -> String {
        switch style {
        case .bold: "**"
        case .italic: "*"
        case .strikethrough: "~~"
        case .underline: isClosing ? "</u>" : "<u>"
        default: ""
        }
    }
}
