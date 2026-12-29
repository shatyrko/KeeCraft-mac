import XCTest
@testable import KeeForge

final class MarkdownNoteTests: XCTestCase {
    private func kinds(_ text: String) -> [MarkdownNote.Kind] { MarkdownNote(markdown: text).blocks.map(\.kind) }

    func testEveryKindOfLineIsRead() {
        XCTAssertEqual(kinds("# Title\ntext\n- one\n1. two\n- [x] done\n- [ ] open\n> said\n---"), [
            .heading(1), .body, .bullet, .numbered, .check(true), .check(false), .quote(1), .rule,
        ])
    }

    func testStylesAndLinksAreRead() {
        let runs = MarkdownNote.runs(in: "a **b** *c* ~~d~~ `e` [f](https://example.com)")
        XCTAssertEqual(runs.first { $0.text == "b" }?.style, .bold)
        XCTAssertEqual(runs.first { $0.text == "c" }?.style, .italic)
        XCTAssertEqual(runs.first { $0.text == "d" }?.style, .strikethrough)
        XCTAssertEqual(runs.first { $0.text == "e" }?.style, .code)
        XCTAssertEqual(runs.first { $0.text == "f" }?.link, "https://example.com")
    }

    func testPlainTextIsNotTakenForMarkdown() {
        for text in ["2 * 3 * 4", "snake_case_name", "a_b", "5 < 6"] {
            XCTAssertEqual(MarkdownNote.runs(in: text).map(\.style), [[]], text)
            XCTAssertEqual(MarkdownNote.runs(in: text).map(\.text).joined(), text)
        }
    }

    /// Saving a note a second time must not change it.
    func testWritingAndReadingAgainGivesTheSameNote() {
        let notes = [
            "# Title\n\nSome **bold** and *italic* text with `code`.\n\n- one\n  - two\n- three\n\n1. first\n2. second",
            "- [ ] open\n- [x] done\n\n> said\n\n---\n\nend",
            "| A | B |\n| :-- | --: |\n| 1 | 2 |",
            "```swift\nlet a = \"*b*\"\n```",
            "a \\*b\\* c\n\\# no heading",
        ]
        for text in notes {
            let first = MarkdownNote(markdown: text)
            let written = first.markdown
            XCTAssertEqual(MarkdownNote(markdown: written), first, text)
            XCTAssertEqual(MarkdownNote(markdown: written).markdown, written, text)
        }
    }
}
