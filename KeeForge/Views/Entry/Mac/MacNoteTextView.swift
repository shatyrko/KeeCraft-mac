#if os(macOS)
import AppKit

// MARK: - Paragraph attributes

/// The table a cell's paragraph belongs to; one object per table.
final class MacNoteTable: NSObject {
    let table = NSTextTable()
    var alignments: [MarkdownNote.Alignment]

    init(alignments: [MarkdownNote.Alignment]) {
        self.alignments = alignments
        super.init()
        table.numberOfColumns = alignments.count
        table.layoutAlgorithm = .automaticLayoutAlgorithm
        table.collapsesBorders = true
        table.hidesEmptyCells = false
        // The outer border is drawn outside the content and would be cut off at the full width.
        table.setContentWidth(99.6, type: .percentageValueType)
    }
}

/// What a paragraph is, kept on every character of it and on its line break.
struct MacNoteParagraph: Hashable {
    struct Cell: Hashable {
        let table: MacNoteTable
        var row: Int
        var column: Int
    }

    var kind: MarkdownNote.Kind = .body
    var level = 0
    var cell: Cell?
}

extension NSAttributedString.Key {
    static let noteParagraph = NSAttributedString.Key("KeeForgeNoteParagraph")
    static let noteStyle = NSAttributedString.Key("KeeForgeNoteStyle")
    static let noteLink = NSAttributedString.Key("KeeForgeNoteLink")
}

// MARK: - Look

/// The note's type sizes, spacing and colours, after Apple Notes.
@MainActor
enum MacNoteStyle {
    static let indentWidth: CGFloat = 26
    static let accent = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1) : NSColor(srgbRed: 0.90, green: 0.68, blue: 0.02, alpha: 1)
    }
    static let codeBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.055)
    }

    static func font(_ kind: MarkdownNote.Kind, _ style: MarkdownNote.Style, isTableHeader: Bool = false) -> NSFont {
        let size: CGFloat
        var weight = NSFont.Weight.regular
        switch kind {
        case .heading(1): (size, weight) = (26, .bold)
        case .heading(2): (size, weight) = (19, .bold)
        case .heading: (size, weight) = (15, .semibold)
        default: size = 14
        }
        if isTableHeader { weight = .semibold }
        if style.contains(.bold), weight == .regular { weight = .bold }
        var isMono = style.contains(.code)
        if case .code = kind { isMono = true }
        let font = isMono ? NSFont.monospacedSystemFont(ofSize: size - 1.5, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        return style.contains(.italic) ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
    }

    static func textIndent(_ paragraph: MacNoteParagraph) -> CGFloat {
        switch paragraph.kind {
        case .bullet, .numbered, .check: indentWidth * CGFloat(paragraph.level + 1)
        case .quote(let level): 16 * CGFloat(level)
        case .code: 12
        default: 0
        }
    }

    static func attributes(_ paragraph: MacNoteParagraph, _ style: MarkdownNote.Style,
                           link: String?) -> [NSAttributedString.Key: Any] {
        let layout = NSMutableParagraphStyle()
        layout.lineSpacing = 2
        layout.paragraphSpacing = 3
        let indent = textIndent(paragraph)
        layout.headIndent = indent
        layout.firstLineHeadIndent = indent
        var color = NSColor.labelColor
        switch paragraph.kind {
        case .heading(1): layout.paragraphSpacing = 6
        case .heading: (layout.paragraphSpacingBefore, layout.paragraphSpacing) = (4, 4)
        case .check(true): color = .secondaryLabelColor
        case .quote: color = .secondaryLabelColor
        case .code:
            layout.tailIndent = -12
            layout.paragraphSpacing = 0
        default: break
        }
        if let cell = paragraph.cell {
            let block = NSTextTableBlock(table: cell.table.table, startingRow: cell.row, rowSpan: 1,
                                         startingColumn: cell.column, columnSpan: 1)
            block.setBorderColor(.separatorColor)
            block.setWidth(1, type: .absoluteValueType, for: .border)
            block.setWidth(7, type: .absoluteValueType, for: .padding)
            layout.textBlocks = [block]
            layout.paragraphSpacing = 0
            if cell.table.alignments.indices.contains(cell.column) {
                switch cell.table.alignments[cell.column] {
                case .center: layout.alignment = .center
                case .right: layout.alignment = .right
                default: break
                }
            }
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .noteParagraph: paragraph, .noteStyle: style.rawValue, .paragraphStyle: layout, .foregroundColor: color,
            .font: font(paragraph.kind, style, isTableHeader: paragraph.cell?.row == 0),
        ]
        if style.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.contains(.underline) { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.contains(.code) { attributes[.backgroundColor] = codeBackground }
        if let link {
            attributes[.noteLink] = link
            if let url = openableURL(link) { attributes[.link] = url }
        }
        return attributes
    }

    /// A note opens web, mail and phone links only: it may come from someone else.
    static func openableURL(_ link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "tel"].contains(scheme) else { return nil }
        return url
    }
}

// MARK: - Markers

/// Draws what the text does not hold: bullets, numbers, check circles, quote bars, rules and code backgrounds.
final class MacNoteLayoutManager: NSLayoutManager {
    static let checkSize: CGFloat = 16

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        // Text views draw on the main thread.
        nonisolated(unsafe) let layout = self
        MainActor.assumeIsolated { layout.drawMarkers(forGlyphRange: glyphsToShow, at: origin) }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    @MainActor
    private func drawMarkers(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        guard let storage = textStorage, storage.length > 0, let container = textContainers.first else { return }
        let text = storage.string as NSString
        var location = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil).location
        let end = NSMaxRange(characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        while location < end {
            let range = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = max(NSMaxRange(range), location + 1)
            guard let paragraph = storage.attribute(.noteParagraph, at: range.location, effectiveRange: nil) as? MacNoteParagraph
            else { continue }
            let lines = lineRect(range, in: container).offsetBy(dx: origin.x, dy: origin.y)
            switch paragraph.kind {
            case .bullet: drawText("•", beside: range, paragraph, at: origin, font: .systemFont(ofSize: 15, weight: .bold))
            case .numbered:
                drawText("\(number(at: range, paragraph)).", beside: range, paragraph, at: origin,
                         font: .monospacedDigitSystemFont(ofSize: 14, weight: .regular))
            case .check(let isDone): drawCheck(isDone, in: checkRect(range, paragraph).offsetBy(dx: origin.x, dy: origin.y))
            case .quote(let level):
                NSColor.tertiaryLabelColor.setFill()
                for bar in 0..<level {
                    // The bar goes on through the space between two quoted paragraphs.
                    let goesOn = isQuote(at: NSMaxRange(range), deeperThan: bar)
                    let rect = NSRect(x: origin.x + 16 * CGFloat(bar) + 2, y: lines.minY, width: 3, height: lines.height + (goesOn ? 3 : 0))
                    rect.fill()
                }
            case .rule:
                NSColor.separatorColor.setFill()
                NSRect(x: origin.x, y: lines.midY, width: container.size.width, height: 1).fill()
            case .code: drawCode(range, paragraph, lines, origin: origin, width: container.size.width)
            default: break
            }
        }
    }

    private func isQuote(at location: Int, deeperThan bar: Int) -> Bool {
        guard let storage = textStorage, location < storage.length,
              case .quote(let level) = (storage.attribute(.noteParagraph, at: location, effectiveRange: nil) as? MacNoteParagraph)?.kind
        else { return false }
        return level > bar
    }

    /// The paragraph's lines, without the space around it.
    private func lineRect(_ range: NSRange, in container: NSTextContainer) -> NSRect {
        var rect = NSRect.null
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { _, used, _, _, _ in
            rect = rect.union(used)
        }
        return rect.isNull ? .zero : rect
    }

    /// One background behind the lines of a block, rounded at its ends.
    @MainActor
    private func drawCode(_ range: NSRange, _ paragraph: MacNoteParagraph, _ lines: NSRect, origin: NSPoint, width: CGFloat) {
        guard let storage = textStorage else { return }
        func continues(at location: Int) -> Bool {
            guard location >= 0, location < storage.length else { return false }
            return (storage.attribute(.noteParagraph, at: location, effectiveRange: nil) as? MacNoteParagraph)?.kind == paragraph.kind
        }
        let hasPrevious = continues(at: range.location - 1)
        let hasNext = continues(at: NSMaxRange(range))
        var rect = NSRect(x: origin.x, y: lines.minY, width: width, height: lines.height)
        if hasPrevious == false { rect = NSRect(x: rect.minX, y: rect.minY - 3, width: rect.width, height: rect.height + 3) }
        rect.size.height += hasNext ? 0 : 3
        let path = NSBezierPath()
        let radius: CGFloat = 6
        let (top, bottom) = (hasPrevious ? 0 : radius, hasNext ? 0 : radius)
        path.move(to: NSPoint(x: rect.minX + top, y: rect.minY))
        path.appendArc(from: NSPoint(x: rect.maxX, y: rect.minY), to: NSPoint(x: rect.maxX, y: rect.maxY), radius: top)
        path.appendArc(from: NSPoint(x: rect.maxX, y: rect.maxY), to: NSPoint(x: rect.minX, y: rect.maxY), radius: bottom)
        path.appendArc(from: NSPoint(x: rect.minX, y: rect.maxY), to: NSPoint(x: rect.minX, y: rect.minY), radius: bottom)
        path.appendArc(from: NSPoint(x: rect.minX, y: rect.minY), to: NSPoint(x: rect.maxX, y: rect.minY), radius: top)
        path.close()
        MacNoteStyle.codeBackground.setFill()
        path.fill()
    }

    /// The baseline of the paragraph's first line, from the container's top.
    private func baseline(_ range: NSRange) -> CGFloat {
        let glyph = glyphIndexForCharacter(at: range.location)
        return lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + self.location(forGlyphAt: glyph).y
    }

    @MainActor
    private func drawText(_ marker: String, beside range: NSRange, _ paragraph: MacNoteParagraph, at origin: NSPoint, font: NSFont) {
        let text = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        let right = origin.x + MacNoteStyle.textIndent(paragraph) - 7
        text.draw(at: NSPoint(x: right - text.size().width, y: origin.y + baseline(range) - font.ascender))
    }

    @MainActor
    func checkRect(_ range: NSRange, _ paragraph: MacNoteParagraph) -> NSRect {
        let size = Self.checkSize
        let middle = baseline(range) - MacNoteStyle.font(.body, []).capHeight / 2
        return NSRect(x: MacNoteStyle.textIndent(paragraph) - size - 6, y: middle - size / 2, width: size, height: size)
    }

    @MainActor
    private func drawCheck(_ isDone: Bool, in rect: NSRect) {
        let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 0.75, dy: 0.75))
        guard isDone else {
            NSColor.tertiaryLabelColor.setStroke()
            circle.lineWidth = 1.25
            circle.stroke()
            return
        }
        MacNoteStyle.accent.setFill()
        circle.fill()
        let tick = NSBezierPath()
        tick.move(to: NSPoint(x: rect.minX + 4.6, y: rect.minY + 8.3))
        tick.line(to: NSPoint(x: rect.minX + 7.0, y: rect.minY + 10.8))
        tick.line(to: NSPoint(x: rect.minX + 11.4, y: rect.minY + 5.4))
        tick.lineWidth = 1.7
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor.white.setStroke()
        tick.stroke()
    }

    /// Counted from the items before it on its level.
    private func number(at range: NSRange, _ paragraph: MacNoteParagraph) -> Int {
        guard let storage = textStorage else { return 1 }
        let text = storage.string as NSString
        var number = 1
        var location = range.location
        while location > 0 {
            let previous = text.paragraphRange(for: NSRange(location: location - 1, length: 0))
            guard let other = storage.attribute(.noteParagraph, at: previous.location, effectiveRange: nil) as? MacNoteParagraph,
                  other.kind.isList, other.level >= paragraph.level else { break }
            if other.level == paragraph.level {
                guard other.kind == .numbered else { break }
                number += 1
            }
            location = previous.location
        }
        return number
    }
}

// MARK: - Text view

/// A Markdown note as formatted text, edited in place like a note in Apple Notes.
///
/// The text ends in a line break of its own that the note does not have, so that an empty last
/// paragraph has a character to carry what it is. The selection never goes past it.
final class MacNoteTextView: NSTextView {
    /// The note's Markdown after a change the user made.
    var onChange: ((String) -> Void)?
    /// A check circle clicked in a note that is only shown.
    var onToggleCheck: ((String) -> Void)?
    /// A double click in a note that is only shown, with the place clicked.
    var onOpen: ((Int) -> Void)?
    var onSelectionChange: (() -> Void)?
    var minimumHeight: CGFloat = 0

    private(set) var note = MarkdownNote(markdown: "")
    private var isRestoring = false
    private var storageStack: NSTextStorage?

    static func make() -> MacNoteTextView {
        let storage = NSTextStorage()
        let layout = MacNoteLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let view = MacNoteTextView(frame: .zero, textContainer: container)
        // A text view does not own its storage.
        view.storageStack = storage
        view.isRichText = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.usesRuler = false
        view.allowsUndo = false
        view.drawsBackground = false
        // SwiftUI sets the height; a view that also sets its own ends up below its place.
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        // Notes hold secrets: nothing may rewrite what was typed.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = NSSize(width: 0, height: 4)
        view.insertionPointColor = MacNoteStyle.accent
        view.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand,
        ]
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    // MARK: Loading and reading

    func load(_ markdown: String) {
        note = MarkdownNote(markdown: markdown)
        let content = Self.text(note.blocks.isEmpty ? [.init()] : note.blocks)
        isRestoring = true
        textStorage?.setAttributedString(content)
        markLinks(in: NSRange(location: 0, length: content.length))
        isRestoring = false
        noteUndo.removeAllActions()
        setSelectedRange(NSRange(location: 0, length: 0))
        needsDisplay = true
    }

    var markdown: String {
        var note = note
        note.blocks = blocks(in: NSRange(location: 0, length: textStorage?.length ?? 0))
        return note.markdown
    }

    /// The blocks as text, each with its line break.
    static func text(_ blocks: [MarkdownNote.Block]) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        func append(_ runs: [MarkdownNote.Run], _ paragraph: MacNoteParagraph) {
            for run in runs {
                result.append(NSAttributedString(string: run.text, attributes: MacNoteStyle.attributes(paragraph, run.style, link: run.link)))
            }
            result.append(NSAttributedString(string: "\n", attributes: MacNoteStyle.attributes(paragraph, [], link: nil)))
        }
        for block in blocks {
            guard case .table(let table) = block.kind else {
                append(block.runs, MacNoteParagraph(kind: block.kind, level: block.level))
                continue
            }
            let shared = MacNoteTable(alignments: table.alignments)
            for (row, cells) in table.rows.enumerated() {
                for (column, runs) in cells.enumerated() {
                    append(runs, MacNoteParagraph(cell: .init(table: shared, row: row, column: column)))
                }
            }
        }
        return result
    }

    func blocks(in range: NSRange) -> [MarkdownNote.Block] {
        guard let storage = textStorage else { return [] }
        let text = storage.string as NSString
        var blocks: [MarkdownNote.Block] = []
        var openTable: MacNoteTable?
        var cells: [Int: [Int: [MarkdownNote.Run]]] = [:]
        func closeTable() {
            guard let table = openTable else { return }
            let columns = table.alignments.indices
            let rows = cells.keys.sorted().map { row in columns.map { cells[row]?[$0] ?? [] } }
            blocks.append(.init(kind: .table(.init(alignments: table.alignments, rows: rows))))
            openTable = nil
            cells = [:]
        }
        var location = range.location
        while location < NSMaxRange(range) {
            let whole = text.paragraphRange(for: NSRange(location: location, length: 0))
            let paragraph = paragraph(at: whole.location)
            var content = NSIntersectionRange(whole, range)
            if NSMaxRange(content) == NSMaxRange(whole) { content.length -= 1 }
            var runs: [MarkdownNote.Run] = []
            if content.length > 0 {
                storage.enumerateAttributes(in: content) { attributes, part, _ in
                    let style = MarkdownNote.Style(rawValue: attributes[.noteStyle] as? Int ?? 0)
                    let link = attributes[.noteLink] as? String
                    let piece = text.substring(with: part)
                    if let last = runs.last, last.style == style, last.link == link {
                        runs[runs.count - 1].text += piece
                    } else {
                        runs.append(.init(text: piece, style: style, link: link))
                    }
                }
            }
            if let cell = paragraph.cell {
                if openTable !== cell.table { closeTable() }
                openTable = cell.table
                cells[cell.row, default: [:]][cell.column, default: []] += runs
            } else {
                closeTable()
                blocks.append(.init(kind: paragraph.kind, level: paragraph.level, runs: runs))
            }
            location = NSMaxRange(whole)
        }
        closeTable()
        return blocks
    }

    private var contentLength: Int { max((textStorage?.length ?? 0) - 1, 0) }
    private var text: NSString { (textStorage?.string ?? "") as NSString }

    func paragraph(at location: Int) -> MacNoteParagraph {
        guard let storage = textStorage, storage.length > 0 else { return MacNoteParagraph() }
        let start = text.paragraphRange(for: NSRange(location: min(location, storage.length - 1), length: 0)).location
        return storage.attribute(.noteParagraph, at: start, effectiveRange: nil) as? MacNoteParagraph ?? MacNoteParagraph()
    }

    var currentParagraph: MacNoteParagraph { paragraph(at: selectedRange().location) }

    /// The styles the whole selection has, or the next typed character gets.
    var currentStyle: MarkdownNote.Style {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else {
            return MarkdownNote.Style(rawValue: typingAttributes[.noteStyle] as? Int ?? 0)
        }
        var style = MarkdownNote.Style(rawValue: 31)
        storage.enumerateAttribute(.noteStyle, in: range) { value, part, _ in
            guard text.substring(with: part) != "\n" else { return }
            style.formIntersection(MarkdownNote.Style(rawValue: value as? Int ?? 0))
        }
        return style
    }

    // MARK: Selection

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        let limit = contentLength
        super.setSelectedRanges(ranges.map { value in
            let range = value.rangeValue
            let start = min(range.location, limit)
            return NSValue(range: NSRange(location: start, length: min(NSMaxRange(range), limit) - start))
        }, affinity: affinity, stillSelecting: stillSelecting)
        guard isRestoring == false else { return }
        updateTypingAttributes()
        onSelectionChange?()
    }

    private func updateTypingAttributes() {
        guard let storage = textStorage, storage.length > 0 else { return }
        let location = min(selectedRange().location, contentLength)
        let start = text.paragraphRange(for: NSRange(location: location, length: 0)).location
        var style: MarkdownNote.Style = []
        if location > start {
            style = MarkdownNote.Style(rawValue: storage.attribute(.noteStyle, at: location - 1, effectiveRange: nil) as? Int ?? 0)
            // Text typed after a code span is no longer code, or a line's end could never leave it.
            let next = MarkdownNote.Style(rawValue: storage.attribute(.noteStyle, at: location, effectiveRange: nil) as? Int ?? 0)
            if next.contains(.code) == false { style.remove(.code) }
        }
        var link: String?
        if location > start, let before = storage.attribute(.noteLink, at: location - 1, effectiveRange: nil) as? String,
           before == storage.attribute(.noteLink, at: location, effectiveRange: nil) as? String { link = before }
        typingAttributes = MacNoteStyle.attributes(paragraph(at: location), style, link: link)
    }

    // MARK: Changes and undo

    /// AppKit's own undo restores text without what its paragraphs were, so the note keeps whole
    /// states, apart from the undo of the window's other fields.
    let noteUndo = UndoManager()

    @objc func undo(_ sender: Any?) { noteUndo.undo() }
    @objc func redo(_ sender: Any?) { noteUndo.redo() }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): isEditable && noteUndo.canUndo
        case #selector(redo(_:)): isEditable && noteUndo.canRedo
        default: super.validateUserInterfaceItem(item)
        }
    }

    private struct Snapshot {
        let text: NSAttributedString
        let selection: NSRange
    }

    /// Where the typing that shares one undo step would go on.
    private var typingEnd: Int?

    private func recordUndo(typingAt location: Int? = nil, length: Int = 0) {
        guard let storage = textStorage, isRestoring == false else { return }
        if let location, location == typingEnd {
            typingEnd = location + length
            return
        }
        typingEnd = location.map { $0 + length }
        register(Snapshot(text: NSAttributedString(attributedString: storage), selection: selectedRange()))
    }

    private func register(_ snapshot: Snapshot) {
        noteUndo.registerUndo(withTarget: self) { view in
            MainActor.assumeIsolated { view.restore(snapshot) }
        }
    }

    private func restore(_ snapshot: Snapshot) {
        guard let storage = textStorage else { return }
        register(Snapshot(text: NSAttributedString(attributedString: storage), selection: selectedRange()))
        typingEnd = nil
        isRestoring = true
        storage.setAttributedString(snapshot.text)
        isRestoring = false
        setSelectedRange(snapshot.selection)
        finish()
    }

    override func shouldChangeText(in range: NSRange, replacementString: String?) -> Bool {
        guard NSMaxRange(range) <= contentLength || replacementString == nil else { return false }
        guard super.shouldChangeText(in: range, replacementString: replacementString) else { return false }
        let typed = replacementString ?? ""
        let isTyping = range.length == 0 && typed.count == 1 && typed != "\n" && typed != " "
        if isTyping { recordUndo(typingAt: range.location, length: (typed as NSString).length) } else { recordUndo() }
        return true
    }

    override func didChangeText() {
        repair()
        super.didChangeText()
        finish()
    }

    private func finish() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
        onChange?(markdown)
        onSelectionChange?()
    }

    /// Replaces text and styles as one change of the user's.
    private func replace(_ range: NSRange, with replacement: NSAttributedString, select selection: NSRange) {
        guard let storage = textStorage, isEditable || onToggleCheck != nil else { return }
        recordUndo()
        storage.replaceCharacters(in: range, with: replacement)
        repair()
        setSelectedRange(selection)
        super.didChangeText()
        finish()
    }

    /// Every character gets the paragraph its first one says, and the look that goes with it.
    private func repair() {
        guard let storage = textStorage, storage.length > 0 else { return }
        isRestoring = true
        storage.beginEditing()
        var location = 0
        while location < storage.length {
            let range = text.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            var own: NSRange = NSRange()
            let first = storage.attribute(.noteParagraph, at: range.location, longestEffectiveRange: &own, in: range) as? MacNoteParagraph
            if first != nil, own.length == range.length, isDirty(range) == false { continue }
            let paragraph = first ?? typingAttributes[.noteParagraph] as? MacNoteParagraph ?? MacNoteParagraph()
            var parts: [(NSRange, MarkdownNote.Style, String?)] = []
            storage.enumerateAttributes(in: range) { attributes, part, _ in
                parts.append((part, MarkdownNote.Style(rawValue: attributes[.noteStyle] as? Int ?? 0), attributes[.noteLink] as? String))
            }
            for (part, style, link) in parts {
                storage.setAttributes(MacNoteStyle.attributes(paragraph, style, link: link), range: part)
            }
        }
        storage.endEditing()
        markLinks(in: text.paragraphRange(for: selectedRange()))
        isRestoring = false
    }

    /// Whether text without the note's attributes got in, as from the input method or a service.
    private func isDirty(_ range: NSRange) -> Bool {
        var isDirty = false
        textStorage?.enumerateAttribute(.noteStyle, in: range) { value, _, stop in
            if value == nil {
                isDirty = true
                stop.pointee = true
            }
        }
        return isDirty
    }

    /// Bare addresses open like links without becoming ones in the Markdown.
    private func markLinks(in range: NSRange) {
        guard let storage = textStorage else { return }
        Self.markLinks(in: storage, range)
    }

    /// Bare addresses open like links, without becoming links of the note.
    static func markLinks(in storage: NSMutableAttributedString, _ range: NSRange) {
        guard range.length > 0 else { return }
        func isCode(at location: Int) -> Bool {
            if case .code = (storage.attribute(.noteParagraph, at: location, effectiveRange: nil) as? MacNoteParagraph)?.kind { return true }
            return MarkdownNote.Style(rawValue: storage.attribute(.noteStyle, at: location, effectiveRange: nil) as? Int ?? 0).contains(.code)
        }
        storage.enumerateAttribute(.noteLink, in: range) { value, part, _ in
            if value == nil { storage.removeAttribute(.link, range: part) }
        }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        detector?.enumerateMatches(in: storage.string, range: range) { match, _, _ in
            guard let match, let url = match.url, isCode(at: match.range.location) == false, MacNoteStyle.openableURL(url.absoluteString) != nil,
                  storage.attribute(.noteLink, at: match.range.location, effectiveRange: nil) == nil else { return }
            storage.addAttribute(.link, value: url, range: match.range)
        }
    }

    // MARK: Paragraph commands

    private var selectedParagraphs: NSRange { text.paragraphRange(for: selectedRange()) }

    /// Rewrites the paragraphs of the selection; the text and the selection stay.
    private func changeParagraphs(in range: NSRange? = nil, _ change: (inout MacNoteParagraph) -> Void) {
        guard let storage = textStorage else { return }
        let range = range ?? selectedParagraphs
        let copy = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let string = copy.string as NSString
        var location = 0
        while location < copy.length {
            let part = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(part)
            guard var paragraph = copy.attribute(.noteParagraph, at: part.location, effectiveRange: nil) as? MacNoteParagraph,
                  paragraph.cell == nil else { continue }
            change(&paragraph)
            var pieces: [(NSRange, MarkdownNote.Style, String?)] = []
            copy.enumerateAttributes(in: part) { attributes, piece, _ in
                pieces.append((piece, MarkdownNote.Style(rawValue: attributes[.noteStyle] as? Int ?? 0), attributes[.noteLink] as? String))
            }
            var isCode = false
            if case .code = paragraph.kind { isCode = true }
            for (piece, style, link) in pieces {
                copy.setAttributes(MacNoteStyle.attributes(paragraph, isCode ? [] : style, link: isCode ? nil : link), range: piece)
            }
        }
        Self.markLinks(in: copy, NSRange(location: 0, length: copy.length))
        replace(range, with: copy, select: selectedRange())
    }

    /// Makes the selection's paragraphs `kind`, or body text again when they all are.
    func setKind(_ kind: MarkdownNote.Kind) {
        func isSame(_ other: MarkdownNote.Kind) -> Bool {
            switch (kind, other) {
            case (.check, .check), (.quote, .quote), (.code, .code): true
            default: kind == other
            }
        }
        var isAll = true
        text.enumerateSubstrings(in: selectedParagraphs, options: [.byParagraphs, .substringNotRequired]) { _, range, _, _ in
            if isSame(self.paragraph(at: range.location).kind) == false { isAll = false }
        }
        changeParagraphs { paragraph in
            let wasList = paragraph.kind.isList
            paragraph.kind = isAll ? .body : kind
            if paragraph.kind.isList == false || wasList == false { paragraph.level = 0 }
        }
        updateTypingAttributes()
    }

    func toggleChecked() {
        changeParagraphs { if case .check(let isDone) = $0.kind { $0.kind = .check(isDone == false) } }
    }

    private func indent(by step: Int) {
        let first = selectedParagraphs.location
        let above = first > 0 ? paragraph(at: first - 1) : nil
        let limit = above.map { $0.kind.isList ? $0.level + 1 : 0 } ?? 0
        changeParagraphs { paragraph in
            guard paragraph.kind.isList else { return }
            paragraph.level = min(max(paragraph.level + step, 0), max(limit, paragraph.level))
        }
    }

    // MARK: Character commands

    func toggle(_ style: MarkdownNote.Style) {
        guard isEditable else { return }
        if case .code = currentParagraph.kind { return }
        let isOn = currentStyle.contains(style)
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage else {
            var typed = currentStyle
            if isOn { typed.remove(style) } else { typed.insert(style) }
            typingAttributes = MacNoteStyle.attributes(currentParagraph, typed, link: typingAttributes[.noteLink] as? String)
            typingEnd = nil
            onSelectionChange?()
            return
        }
        let copy = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        restyle(copy) { old, link in (isOn ? old.subtracting(style) : old.union(style), link) }
        replace(range, with: copy, select: range)
    }

    private func restyle(_ string: NSMutableAttributedString, _ change: (MarkdownNote.Style, String?) -> (MarkdownNote.Style, String?)) {
        string.enumerateAttributes(in: NSRange(location: 0, length: string.length)) { attributes, part, _ in
            guard let paragraph = attributes[.noteParagraph] as? MacNoteParagraph else { return }
            let new = change(MarkdownNote.Style(rawValue: attributes[.noteStyle] as? Int ?? 0), attributes[.noteLink] as? String)
            string.setAttributes(MacNoteStyle.attributes(paragraph, new.0, link: new.1), range: part)
        }
    }

    /// The link at the insertion point, or the selection to make one of.
    var linkSelection: (range: NSRange, text: String, url: String) {
        var range = selectedRange()
        var url = ""
        if let storage = textStorage, range.location < storage.length {
            for location in [range.location, range.location - 1] where location >= 0 {
                var effective = NSRange()
                let whole = NSRange(location: 0, length: storage.length)
                if let link = storage.attribute(.noteLink, at: location, longestEffectiveRange: &effective, in: whole) as? String {
                    url = link
                    if range.length == 0 { range = effective }
                    break
                }
            }
        }
        return (range, text.substring(with: range), url)
    }

    func setLink(_ url: String, text label: String, in range: NSRange) {
        guard NSMaxRange(range) <= contentLength else { return }
        var url = url.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "%20")
        if url.isEmpty == false, url.contains(":") == false { url = (url.contains("@") ? "mailto:" : "https://") + url }
        let label = label.replacingOccurrences(of: "\n", with: " ")
        let shown = label.isEmpty ? url : label
        let paragraph = paragraph(at: range.location)
        let link = NSAttributedString(string: shown, attributes: MacNoteStyle.attributes(paragraph, [], link: url.isEmpty ? nil : url))
        replace(range, with: link, select: NSRange(location: range.location + link.length, length: 0))
    }

    // MARK: Tables

    func insertTable() {
        guard currentParagraph.cell == nil else { return }
        let paragraphs = selectedParagraphs
        let isEmpty = paragraphs.length == 1
        let at = isEmpty ? paragraphs.location : NSMaxRange(paragraphs)
        let table = Self.text([.init(kind: .table(.init(alignments: [.none, .none], rows: [[[], []], [[], []]])))])
        // A table needs a paragraph after it to go on writing in.
        if isEmpty == false || at + 1 >= text.length { table.append(Self.text([.init()])) }
        if isEmpty, at + 1 < text.length {
            replace(NSRange(location: at, length: 0), with: table, select: NSRange(location: at, length: 0))
        } else {
            replace(NSRange(location: at, length: isEmpty ? 1 : 0), with: table, select: NSRange(location: at, length: 0))
        }
    }

    enum TableChange { case addRow, addColumn, deleteRow, deleteColumn, deleteTable }

    func changeTable(_ change: TableChange) {
        guard let cell = currentParagraph.cell, let range = range(of: cell.table),
              case .table(var table) = blocks(in: range).first?.kind else { return }
        var (row, column) = (cell.row, cell.column)
        switch change {
        case .addRow:
            row += 1
            table.rows.insert(Array(repeating: [], count: table.columnCount), at: min(row, table.rows.count))
        case .addColumn:
            column += 1
            table.alignments.insert(.none, at: column)
            for index in table.rows.indices { table.rows[index].insert([], at: column) }
        case .deleteRow:
            table.rows.remove(at: row)
            row = max(row - 1, 0)
        case .deleteColumn:
            table.alignments.remove(at: column)
            for index in table.rows.indices { table.rows[index].remove(at: column) }
            column = max(column - 1, 0)
        case .deleteTable: table.rows = []
        }
        guard table.rows.isEmpty == false, table.alignments.isEmpty == false else {
            replace(range, with: Self.text([.init()]), select: NSRange(location: range.location, length: 0))
            return
        }
        let new = Self.text([.init(kind: .table(table))])
        replace(range, with: new, select: NSRange(location: range.location, length: 0))
        if let table = paragraph(at: range.location).cell?.table { select(row: row, column: column, of: table) }
    }

    private func range(of table: MacNoteTable) -> NSRange? {
        guard let storage = textStorage else { return nil }
        var result: NSRange?
        storage.enumerateAttribute(.noteParagraph, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard (value as? MacNoteParagraph)?.cell?.table === table else { return }
            result = result.map { NSUnionRange($0, range) } ?? range
        }
        return result
    }

    @discardableResult
    private func select(row: Int, column: Int, of table: MacNoteTable) -> Bool {
        guard let storage = textStorage, let whole = range(of: table) else { return false }
        var target: NSRange?
        storage.enumerateAttribute(.noteParagraph, in: whole) { value, range, stop in
            guard let cell = (value as? MacNoteParagraph)?.cell, cell.row == row, cell.column == column else { return }
            target = range
            stop.pointee = true
        }
        guard let target else { return false }
        setSelectedRange(NSRange(location: NSMaxRange(target) - 1, length: 0))
        scrollRangeToVisible(selectedRange())
        return true
    }

    private func moveCell(by step: Int, addsRow: Bool) {
        guard let cell = currentParagraph.cell else { return }
        let columns = cell.table.alignments.count
        let index = cell.row * columns + cell.column + step
        guard index >= 0 else { return }
        if select(row: index / columns, column: index % columns, of: cell.table) == false, addsRow {
            changeTable(.addRow)
            if let table = currentParagraph.cell?.table { select(row: index / columns, column: 0, of: table) }
        }
    }

    // MARK: Keys

    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return }
        let selection = selectedRange()
        var paragraph = currentParagraph
        if let cell = paragraph.cell {
            if select(row: cell.row + 1, column: cell.column, of: cell.table) == false { moveCell(by: cell.table.alignments.count, addsRow: true) }
            return
        }
        let range = text.paragraphRange(for: NSRange(location: selection.location, length: 0))
        let line = text.substring(with: NSRange(location: range.location, length: range.length - 1))
        let atEnd = selection.length == 0 && selection.location == NSMaxRange(range) - 1
        if atEnd, paragraph.kind == .body, let kind = Self.lineShortcut(line) {
            var blocks: [MarkdownNote.Block] = [.init(kind: kind)]
            if kind == .rule { blocks.append(.init()) }
            replace(range, with: Self.text(blocks), select: NSRange(location: range.location + blocks.count - 1, length: 0))
            return
        }
        if line.isEmpty, atEnd {
            // Return on an empty item steps out of the list, the quote or the code.
            if paragraph.kind.isList, paragraph.level > 0 { return indent(by: -1) }
            var leaves = paragraph.kind.isList
            if case .quote = paragraph.kind { leaves = true }
            if case .code = paragraph.kind { leaves = NSMaxRange(range) >= text.length || self.paragraph(at: NSMaxRange(range)).kind != paragraph.kind }
            if leaves {
                changeParagraphs { $0 = MacNoteParagraph() }
                updateTypingAttributes()
                return
            }
        }
        let breakText = NSAttributedString(string: "\n", attributes: MacNoteStyle.attributes(paragraph, [], link: nil))
        switch paragraph.kind {
        case .heading where atEnd, .rule: paragraph.kind = .body
        case .check: paragraph.kind = .check(false)
        default: break
        }
        guard let storage = textStorage else { return }
        // The rest of the paragraph moves down with the new paragraph's kind.
        let last = text.paragraphRange(for: NSRange(location: NSMaxRange(selection), length: 0))
        let rest = NSRange(location: NSMaxRange(selection), length: NSMaxRange(last) - NSMaxRange(selection))
        let moved = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: rest))
        moved.addAttribute(.noteParagraph, value: paragraph, range: NSRange(location: 0, length: moved.length))
        restyle(moved) { ($0, $1) }
        let new = NSMutableAttributedString(attributedString: breakText)
        new.append(moved)
        replace(NSUnionRange(selection, rest), with: new, select: NSRange(location: selection.location + 1, length: 0))
        scrollRangeToVisible(selectedRange())
    }

    override func deleteBackward(_ sender: Any?) {
        let selection = selectedRange()
        let range = text.paragraphRange(for: NSRange(location: selection.location, length: 0))
        let paragraph = currentParagraph
        if selection.length == 0, selection.location == range.location {
            if paragraph.cell != nil { return }
            if paragraph.kind != .body {
                if paragraph.kind.isList, paragraph.level > 0 { return indent(by: -1) }
                changeParagraphs { $0 = MacNoteParagraph() }
                updateTypingAttributes()
                return
            }
            // Text cannot join a table's last cell.
            if range.location > 0, self.paragraph(at: range.location - 1).cell != nil {
                if range.length == 1, range.location < contentLength {
                    replace(range, with: NSAttributedString(), select: NSRange(location: range.location - 1, length: 0))
                }
                return
            }
        }
        if crossesCells(selection) { return clearCells(selection) }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        let selection = selectedRange()
        if crossesCells(selection) { return clearCells(selection) }
        if selection.length == 0, selection.location < contentLength, text.substring(with: NSRange(location: selection.location, length: 1)) == "\n",
           paragraph(at: selection.location).cell != nil || paragraph(at: selection.location + 1).cell != nil { return }
        super.deleteForward(sender)
    }

    /// Whether deleting `range` as text would tear a table's cells apart.
    private func crossesCells(_ range: NSRange) -> Bool {
        guard range.length > 0 else { return false }
        let (first, last) = (paragraph(at: range.location).cell, paragraph(at: NSMaxRange(range)).cell)
        return first != last
    }

    /// Empties the selected cells and deletes the selected text outside them. A table selected whole goes.
    private func clearCells(_ selection: NSRange) {
        guard let storage = textStorage else { return }
        var range = selection
        let new = NSMutableAttributedString()
        var location = selection.location
        while location < NSMaxRange(selection) {
            let paragraphRange = text.paragraphRange(for: NSRange(location: location, length: 0))
            let end = NSMaxRange(paragraphRange) - 1
            location = NSMaxRange(paragraphRange)
            guard let table = paragraph(at: paragraphRange.location).cell?.table, let whole = self.range(of: table) else { continue }
            if whole.location >= selection.location, NSMaxRange(whole) - 1 <= NSMaxRange(selection) {
                if end >= NSMaxRange(selection) {
                    // The selection stops before the last cell's line break, which has to go too.
                    range.length = end + 1 - range.location
                    new.append(Self.text([.init()]))
                }
            } else if end < NSMaxRange(selection) {
                new.append(storage.attributedSubstring(from: NSRange(location: end, length: 1)))
            }
        }
        replace(range, with: new, select: NSRange(location: range.location, length: 0))
        updateTypingAttributes()
    }

    override func insertTab(_ sender: Any?) {
        if currentParagraph.cell != nil { return moveCell(by: 1, addsRow: true) }
        if currentParagraph.kind.isList { return indent(by: 1) }
        super.insertTab(sender)
    }

    override func insertBacktab(_ sender: Any?) {
        if currentParagraph.cell != nil { return moveCell(by: -1, addsRow: false) }
        if currentParagraph.kind.isList { return indent(by: -1) }
        super.insertBacktab(sender)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        if crossesCells(selectedRange()) { clearCells(selectedRange()) }
        if currentParagraph.kind == .rule { changeParagraphs { $0 = MacNoteParagraph() }; updateTypingAttributes() }
        super.insertText(string, replacementRange: replacementRange)
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        if typed == " " { applyMarkerShortcut() } else if typed == "*" || typed == "`" { applyInlineShortcut() }
    }

    private static func lineShortcut(_ line: String) -> MarkdownNote.Kind? {
        if line == "---" || line == "***" { return .rule }
        guard line.hasPrefix("```"), line.dropFirst(3).allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return .code(info: String(line.dropFirst(3)))
    }

    /// "- ", "1. ", "[] ", "# " and "> " typed at a paragraph's start make it what they stand for.
    private func applyMarkerShortcut() {
        let location = selectedRange().location
        let range = text.paragraphRange(for: NSRange(location: location, length: 0))
        let paragraph = currentParagraph
        guard paragraph.cell == nil, paragraph.kind == .body || paragraph.kind == .bullet else { return }
        let marker = text.substring(with: NSRange(location: range.location, length: location - range.location))
        let kind: MarkdownNote.Kind
        switch (paragraph.kind, marker) {
        case (.body, "- "), (.body, "* "), (.body, "+ "): kind = .bullet
        case (.body, "1. "), (.body, "1) "): kind = .numbered
        case (_, "[] "), (_, "[ ] "): kind = .check(false)
        case (_, "[x] "): kind = .check(true)
        case (.body, "# "): kind = .heading(1)
        case (.body, "## "): kind = .heading(2)
        case (.body, "### "): kind = .heading(3)
        case (.body, "> "): kind = .quote(1)
        default: return
        }
        guard let storage = textStorage else { return }
        let length = (marker as NSString).length
        let rest = NSMutableAttributedString(attributedString: storage.attributedSubstring(
            from: NSRange(location: range.location + length, length: range.length - length)))
        rest.addAttribute(.noteParagraph, value: MacNoteParagraph(kind: kind, level: paragraph.level),
                          range: NSRange(location: 0, length: rest.length))
        restyle(rest) { ($0, $1) }
        replace(range, with: rest, select: NSRange(location: range.location, length: 0))
        updateTypingAttributes()
    }

    /// `**bold**` and `` `code` `` typed in full; a single star stays, since passwords have them.
    private func applyInlineShortcut() {
        let location = selectedRange().location
        let start = text.paragraphRange(for: NSRange(location: location, length: 0)).location
        if case .code = currentParagraph.kind { return }
        let line = text.substring(with: NSRange(location: start, length: location - start)) as NSString
        for (pattern, style) in [(#"(?:^|(?<=[\s(]))\*\*(\S|\S.*?\S)\*\*$"#, MarkdownNote.Style.bold), (#"(?:^|(?<=[\s(]))`([^`]+)`$"#, .code)] {
            guard let expression = try? NSRegularExpression(pattern: pattern),
                  let match = expression.firstMatch(in: line as String, range: NSRange(location: 0, length: line.length)) else { continue }
            let label = line.substring(with: match.range(at: 1))
            let new = NSAttributedString(string: label, attributes: MacNoteStyle.attributes(currentParagraph, style, link: nil))
            replace(NSRange(location: start + match.range.location, length: match.range.length), with: new,
                    select: NSRange(location: start + match.range.location + new.length, length: 0))
            typingAttributes = MacNoteStyle.attributes(currentParagraph, [], link: nil)
            return
        }
    }

    /// The shortcuts of Apple Notes, while the note has the focus.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isEditable, window?.firstResponder === self, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if modifiers == .command {
            switch key {
            case "b": toggle(.bold)
            case "i": toggle(.italic)
            case "u": toggle(.underline)
            case "'": setKind(.quote(1))
            case "k": onLinkRequest?()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        guard modifiers == [.command, .shift] else { return super.performKeyEquivalent(with: event) }
        // The digits by key, since Shift turns them into other characters.
        switch (key, event.keyCode) {
        case ("t", _): setKind(.heading(1))
        case ("h", _): setKind(.heading(2))
        case ("j", _): setKind(.heading(3))
        case ("b", _): setBody()
        case ("m", _): setKind(.code(info: ""))
        case ("l", _): setKind(.check(false))
        case ("u", _): toggleChecked()
        case ("x", _): toggle(.strikethrough)
        case (_, 26): setKind(.bullet)
        case (_, 25): setKind(.numbered)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    var onLinkRequest: (() -> Void)?

    func setBody() {
        changeParagraphs { $0 = MacNoteParagraph() }
        updateTypingAttributes()
    }

    // MARK: Pasteboard

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// Several lines copy as Markdown; a piece of one line is exactly the text it shows.
    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let range = selectedRange()
        let shown = text.substring(with: range)
        let isOneLine = shown.contains("\n") == false
        pasteboard.clearContents()
        return pasteboard.setString(isOneLine ? shown : MarkdownNote(blocks: blocks(in: range)).markdown, forType: .string)
    }

    override func paste(_ sender: Any?) { insert(NSPasteboard.general.string(forType: .string), asMarkdown: true) }
    override func pasteAsPlainText(_ sender: Any?) { insert(NSPasteboard.general.string(forType: .string), asMarkdown: false) }
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        insert(pasteboard.string(forType: .string), asMarkdown: true)
        return true
    }

    /// One line goes in as it is, so a pasted password keeps its stars; several are read as Markdown.
    func insert(_ pasted: String?, asMarkdown: Bool) {
        guard isEditable, let pasted, pasted.isEmpty == false else { return }
        if crossesCells(selectedRange()) { clearCells(selectedRange()) }
        let selection = selectedRange()
        let paragraph = currentParagraph
        var pastedText = pasted.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let new = NSMutableAttributedString()
        var isCode = false
        if case .code = paragraph.kind { isCode = true }
        if paragraph.cell != nil { pastedText = pastedText.replacingOccurrences(of: "\n", with: " ") }
        if pastedText.contains("\n") == false || isCode || asMarkdown == false {
            let style = MarkdownNote.Style(rawValue: typingAttributes[.noteStyle] as? Int ?? 0)
            new.append(NSAttributedString(string: pastedText, attributes: MacNoteStyle.attributes(paragraph, style, link: nil)))
        } else {
            new.append(Self.text(MarkdownNote(markdown: pastedText).blocks))
            let range = text.paragraphRange(for: NSRange(location: selection.location, length: 0))
            // Joins the line it is pasted into, except where a table has to stay whole.
            let last = new.attribute(.noteParagraph, at: new.length - 1, effectiveRange: nil) as? MacNoteParagraph
            let startsWithTable = (new.attribute(.noteParagraph, at: 0, effectiveRange: nil) as? MacNoteParagraph)?.cell != nil
            if last?.cell == nil { new.deleteCharacters(in: NSRange(location: new.length - 1, length: 1)) }
            if startsWithTable, selection.location > range.location {
                new.insert(NSAttributedString(string: "\n", attributes: MacNoteStyle.attributes(paragraph, [], link: nil)), at: 0)
            }
        }
        replace(selection, with: new, select: NSRange(location: selection.location + new.length, length: 0))
        markLinks(in: text.paragraphRange(for: NSRange(location: selection.location, length: new.length)))
        scrollRangeToVisible(selectedRange())
    }

    // MARK: Mouse

    private func checkbox(at point: NSPoint) -> NSRange? {
        guard let layout = layoutManager as? MacNoteLayoutManager, let container = textContainer, text.length > 0 else { return nil }
        let inside = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: inside, in: container)
        guard glyph < layout.numberOfGlyphs else { return nil }
        let range = text.paragraphRange(for: NSRange(location: layout.characterIndexForGlyph(at: glyph), length: 0))
        let paragraph = paragraph(at: range.location)
        guard case .check = paragraph.kind, layout.checkRect(range, paragraph).insetBy(dx: -4, dy: -4).contains(inside) else { return nil }
        return range
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if isEditable || onToggleCheck != nil, let range = checkbox(at: point) {
            changeParagraphs(in: range) { if case .check(let isDone) = $0.kind { $0.kind = .check(isDone == false) } }
            if isEditable == false { onToggleCheck?(markdown) }
            return
        }
        if isEditable == false, event.clickCount == 2, let onOpen {
            onOpen(characterIndexForInsertion(at: point))
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        if isEditable || onToggleCheck != nil, checkbox(at: convert(event.locationInWindow, from: nil)) != nil { NSCursor.pointingHand.set() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
#endif
