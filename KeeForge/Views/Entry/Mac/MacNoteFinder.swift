#if os(macOS)
import AppKit
import SwiftUI

/// Search inside the note on screen. The window's search field works here once the note was
/// clicked, and in the entries again once the list or the sidebar was.
@MainActor @Observable
final class MacNoteFinder {
    private(set) var isInNote = false
    private(set) var query = ""
    private(set) var matchCount = 0
    /// The match the arrows are at, counted from 0.
    private(set) var current: Int?
    /// The view that shows the note's text now, if one does.
    @ObservationIgnored var textView: () -> NSTextView? = { nil }
    @ObservationIgnored private var matches: [NSRange] = []
    @ObservationIgnored private weak var highlighted: NSTextView?
    @ObservationIgnored private var refreshes = false

    /// The note was clicked. What was searched in the entries stays on if the note has it too.
    func enter(carrying entrySearch: String) {
        guard isInNote == false, let view = textView() else { return }
        isInNote = true
        let carried = entrySearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if carried.isEmpty == false, Self.ranges(of: carried, in: view.string).isEmpty == false {
            query = carried
            update(keepingPlace: true)
        }
    }

    func leave() {
        guard isInNote || query.isEmpty == false else { return }
        isInNote = false
        query = ""
        update(keepingPlace: false)
    }

    func search(_ text: String) {
        guard text != query else { return }
        query = text
        update(keepingPlace: false)
        if matches.isEmpty == false { go(to: firstMatchFromSelection()) }
    }

    func step(by step: Int) {
        guard matches.isEmpty == false else { return NSSound.beep() }
        guard let current else { return go(to: step > 0 ? firstMatchFromSelection() : matches.count - 1) }
        go(to: (current + step + matches.count) % matches.count)
    }

    /// The text changed, or another view shows it.
    func refresh() {
        guard query.isEmpty == false, refreshes == false else { return }
        refreshes = true
        // Not inside the edit that changed it.
        Task { @MainActor [weak self] in
            self?.refreshes = false
            self?.update(keepingPlace: true)
        }
    }

    static func ranges(of query: String, in text: String) -> [NSRange] {
        guard query.isEmpty == false else { return [] }
        let text = text as NSString
        var found: [NSRange] = []
        var start = 0
        while start < text.length {
            let range = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive],
                                   range: NSRange(location: start, length: text.length - start))
            guard range.location != NSNotFound, range.length > 0 else { break }
            found.append(range)
            start = NSMaxRange(range)
        }
        return found
    }

    private func firstMatchFromSelection() -> Int {
        let place = textView()?.selectedRange().location ?? 0
        return matches.firstIndex { $0.location >= place } ?? 0
    }

    private func update(keepingPlace: Bool) {
        let view = textView()
        matches = view.map { Self.ranges(of: query, in: $0.string) } ?? []
        if matchCount != matches.count { matchCount = matches.count }
        let place = keepingPlace ? current.map { min($0, matches.count - 1) }.flatMap { $0 < 0 ? nil : $0 } : nil
        if current != place { current = place }
        highlight(in: view)
    }

    private func go(to index: Int) {
        guard matches.indices.contains(index), let view = textView() else { return }
        current = index
        highlight(in: view)
        // Only the place: a selection would grey the match out while the search field has the focus.
        if view.isSelectable { view.setSelectedRange(NSRange(location: matches[index].location, length: 0)) }
        view.scrollRangeToVisible(matches[index])
        view.showFindIndicator(for: matches[index])
    }

    /// Drawn over the text, never part of it.
    private func highlight(in view: NSTextView?) {
        if let highlighted, let layout = Self.layout(of: highlighted) {
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: (highlighted.string as NSString).length))
        }
        highlighted = nil
        guard let view, let layout = Self.layout(of: view), matches.isEmpty == false else { return }
        highlighted = view
        for (index, range) in matches.enumerated() {
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(index == current ? 0.75 : 0.25),
                                         forCharacterRange: range)
        }
    }

    /// Asking a TextKit 2 view for its layout manager would turn it into a TextKit 1 view.
    private static func layout(of view: NSTextView) -> NSLayoutManager? {
        view.textLayoutManager == nil ? view.layoutManager : nil
    }
}

/// How many matches the note has, and the way through them.
struct MacNoteFindBar: View {
    let finder: MacNoteFinder

    private var text: String {
        if finder.matchCount == 0 { return String(localized: "Not found") }
        if let current = finder.current { return String(localized: "\(current + 1) of \(finder.matchCount)") }
        return String(localized: "Found: \(finder.matchCount)")
    }

    var body: some View {
        if finder.query.isEmpty == false {
            HStack(spacing: 2) {
                Text(text)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .accessibilityIdentifier("note.find.count")
                button("chevron.up", String(localized: "Previous Match (⇧⌘G)")) { finder.step(by: -1) }
                button("chevron.down", String(localized: "Next Match (⌘G)")) { finder.step(by: 1) }
            }
            .padding(4)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.separator, lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
            .padding(.trailing, 14)
            .padding(.top, 6)
        }
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(finder.matchCount == 0)
        .macHelp(label)
        .accessibilityLabel(label)
    }
}

/// The Markdown of a note that is only read, in a view that can be searched.
struct MacNoteSourceText: NSViewRepresentable {
    let text: String
    let isSelectable: Bool

    func makeNSView(context: Context) -> MacNoteSourceTextView { MacNoteSourceTextView.make() }

    func updateNSView(_ view: MacNoteSourceTextView, context: Context) {
        view.isSelectable = isSelectable
        guard view.string != text else { return }
        view.string = text
        view.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
        view.textColor = .labelColor
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MacNoteSourceTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < CGFloat.greatestFiniteMagnitude,
              let container = view.textContainer, let layout = view.layoutManager else { return nil }
        defer { if view.frame.width > 0 { container.size.width = view.frame.width } }
        container.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}

final class MacNoteSourceTextView: NSTextView {
    private var storageStack: NSTextStorage?

    static func make() -> MacNoteSourceTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let view = MacNoteSourceTextView(frame: .zero, textContainer: container)
        // A text view does not own its storage.
        view.storageStack = storage
        view.isEditable = false
        view.isRichText = false
        view.drawsBackground = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
}
#endif
