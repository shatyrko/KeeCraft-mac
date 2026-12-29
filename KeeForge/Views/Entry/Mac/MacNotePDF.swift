#if os(macOS)
import AppKit

/// A Markdown note as PDF pages, drawn as the note's own page shows it in the light appearance.
///
/// The text is laid out once in a column of any height and then cut into pages between lines, so
/// what the layout manager draws beside the text (bullets, circles, bars, tables) stays with it.
@MainActor
enum MacNotePDF {
    struct Content {
        var markdown: String
        /// Nil leaves them out.
        var title: String?
        var date: String?
    }

    struct Layout {
        var paper = NSSize(width: 595, height: 842)
        var margin: CGFloat = 56
        /// Of the sizes on screen, which are larger than those of a printed page.
        var scale: CGFloat = 0.8
        var showsPageNumbers = true
        /// Opens the file; empty leaves it open to anyone.
        var password = ""
    }

    static let maximumPasswordLength = 32

    /// PDF passwords are up to 32 ASCII characters.
    static func isUsablePassword(_ password: String) -> Bool {
        password.allSatisfy { $0.isASCII && $0.isNewline == false } && password.utf8.count <= maximumPasswordLength
    }

    static func data(_ content: Content, _ layout: Layout = Layout()) -> Data? {
        guard isUsablePassword(layout.password), let appearance = NSAppearance(named: .aqua) else { return nil }
        var data: Data?
        appearance.performAsCurrentDrawingAppearance { data = draw(content, layout) }
        return data
    }

    // MARK: - Text

    private static func text(_ content: Content, scale: CGFloat) -> NSAttributedString {
        var note = MarkdownNote(markdown: content.markdown)
        if let title = content.title, title.isEmpty == false, note.startsWithTitle(title) == false {
            note.blocks.insert(.init(kind: .heading(1), runs: [.init(text: title)]), at: 0)
        }
        let text = MacNoteTextView.text(note.blocks.isEmpty ? [.init()] : note.blocks)
        MacNoteTextView.markLinks(in: text, NSRange(location: 0, length: text.length))
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard value != nil else { return }
            text.addAttributes([.foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue], range: range)
        }
        if let date = content.date {
            var attributes = MacNoteStyle.attributes(MacNoteParagraph(), [], link: nil)
            attributes[.font] = NSFont.systemFont(ofSize: 9 / scale)
            attributes[.foregroundColor] = NSColor.secondaryLabelColor
            text.insert(NSAttributedString(string: date + "\n", attributes: attributes), at: 0)
        }
        return text
    }

    // MARK: - Pages

    private static func draw(_ content: Content, _ options: Layout) -> Data? {
        let scale = options.scale
        let column = NSSize(width: (options.paper.width - options.margin * 2) / scale,
                            height: (options.paper.height - options.margin * 2) / scale)
        let storage = NSTextStorage(attributedString: text(content, scale: scale))
        let layout = MacNoteLayoutManager()
        let container = NSTextContainer(size: CGSize(width: column.width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        let pages = pages(of: layout, storage, container, height: column.height)
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: options.paper)
        var info: [CFString: Any] = [kCGPDFContextCreator: "KeeWarden"]
        if let title = content.title { info[kCGPDFContextTitle] = title }
        if options.password.isEmpty == false {
            info[kCGPDFContextUserPassword] = options.password
            info[kCGPDFContextOwnerPassword] = options.password
            info[kCGPDFContextEncryptionKeyLength] = 128
        }
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary) else { return nil }
        for (index, page) in pages.enumerated() {
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            context.saveGState()
            // From the page's bottom-left corner to the text's top-left one.
            context.translateBy(x: options.margin, y: options.paper.height - options.margin)
            context.scaleBy(x: scale, y: -scale)
            context.clip(to: CGRect(x: -4, y: 0, width: column.width + 8, height: page.upperBound - page.lowerBound))
            context.translateBy(x: 0, y: -page.lowerBound)
            let area = CGRect(x: 0, y: page.lowerBound, width: column.width, height: page.upperBound - page.lowerBound)
            let glyphs = layout.glyphRange(forBoundingRect: area, in: container)
            layout.drawBackground(forGlyphRange: glyphs, at: .zero)
            layout.drawGlyphs(forGlyphRange: glyphs, at: .zero)
            context.restoreGState()
            if options.showsPageNumbers, pages.count > 1 { drawNumber(index + 1, of: pages.count, options, in: context) }
            NSGraphicsContext.restoreGraphicsState()
            addLinks(in: glyphs, on: page, layout, storage, container, options, to: context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private static func drawNumber(_ number: Int, of count: Int, _ options: Layout, in context: CGContext) {
        let text = NSAttributedString(string: "\(number) / \(count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        context.saveGState()
        context.translateBy(x: 0, y: options.paper.height)
        context.scaleBy(x: 1, y: -1)
        text.draw(at: NSPoint(x: (options.paper.width - text.size().width) / 2, y: options.paper.height - options.margin / 2 - 6))
        context.restoreGState()
    }

    private static func addLinks(in glyphs: NSRange, on page: Range<CGFloat>, _ layout: NSLayoutManager, _ storage: NSTextStorage,
                                 _ container: NSTextContainer, _ options: Layout, to context: CGContext) {
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.link, in: characters) { value, range, _ in
            guard let url = value as? URL else { return }
            let none = NSRange(location: NSNotFound, length: 0)
            layout.enumerateEnclosingRects(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                                           withinSelectedGlyphRange: none, in: container) { rect, _ in
                guard rect.minY < page.upperBound, rect.maxY > page.lowerBound else { return }
                context.setURL(url as CFURL, for: CGRect(
                    x: options.margin + rect.minX * options.scale,
                    y: options.paper.height - options.margin - (rect.maxY - page.lowerBound) * options.scale,
                    width: rect.width * options.scale, height: rect.height * options.scale))
            }
        }
    }

    /// Cuts the column between lines and table rows, and keeps a heading with what follows it.
    private static func pages(of layout: NSLayoutManager, _ storage: NSTextStorage, _ container: NSTextContainer,
                              height: CGFloat) -> [Range<CGFloat>] {
        var lines: [(rect: CGRect, isHeading: Bool)] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { rect, _, _, glyphs, _ in
            let character = layout.characterIndexForGlyph(at: glyphs.location)
            let attributes = storage.attributes(at: character, effectiveRange: nil)
            var rect = rect
            // A cell is taller than its text by its padding and its row's tallest cell.
            if let block = (attributes[.paragraphStyle] as? NSParagraphStyle)?.textBlocks.last {
                rect = rect.union(layout.boundsRect(for: block, glyphRange: glyphs))
            }
            var isHeading = false
            if case .heading = (attributes[.noteParagraph] as? MacNoteParagraph)?.kind { isHeading = true }
            lines.append((rect, isHeading))
        }
        let end = max(lines.map(\.rect.maxY).max() ?? 0, 1)
        var pages: [Range<CGFloat>] = []
        var start: CGFloat = 0
        while end - start > height {
            var cut = start + height
            while let line = lines.first(where: { $0.rect.minY < cut - 0.01 && $0.rect.maxY > cut + 0.01 && $0.rect.minY > start }) {
                cut = line.rect.minY
            }
            // The first line below the cut follows a heading: the heading goes with it.
            while let last = lines.last(where: { $0.rect.maxY <= cut + 0.01 }), last.isHeading, last.rect.minY > start {
                cut = last.rect.minY
            }
            pages.append(start..<cut)
            start = cut
        }
        pages.append(start..<max(end, start + 1))
        return pages
    }
}

extension MarkdownNote {
    /// Whether the note opens with its own title, which an export then does not repeat.
    func startsWithTitle(_ title: String) -> Bool {
        guard let first = blocks.first, first.kind == .heading(1) else { return false }
        return first.runs.map(\.text).joined() == title
    }
}
#endif
