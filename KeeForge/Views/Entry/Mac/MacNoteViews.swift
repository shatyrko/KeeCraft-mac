#if os(macOS)
import AppKit
import SwiftUI

extension EntryType {
    /// Whether an entry of this type is a page of text rather than a card of fields.
    var isSecureNote: Bool { builtInID == "builtin:secure-note" }
}

// MARK: - Text

/// What the toolbar's format buttons know of the note being edited, and its way to change it.
@MainActor @Observable
final class MacNoteEditorModel {
    @ObservationIgnored fileprivate(set) weak var textView: MacNoteTextView?
    fileprivate(set) var kind: MarkdownNote.Kind = .body
    fileprivate(set) var style: MarkdownNote.Style = []
    fileprivate(set) var isInTable = false
    /// Bumped by ⌘K, which opens the link form.
    fileprivate(set) var linkRequestID = 0

    fileprivate func refresh() {
        guard let textView else { return }
        let paragraph = textView.currentParagraph
        if kind != paragraph.kind { kind = paragraph.kind }
        if style != textView.currentStyle { style = textView.currentStyle }
        if isInTable != (paragraph.cell != nil) { isInTable = paragraph.cell != nil }
    }

    func perform(_ change: (MacNoteTextView) -> Void) {
        guard let textView else { return }
        change(textView)
        focus()
    }

    func focus() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }
}

/// A Markdown note as formatted text, as tall as its content.
struct MacNoteText: NSViewRepresentable {
    let markdown: String
    var isEditable = false
    var isSelectable = true
    var minimumHeight: CGFloat = 0
    /// Where the insertion point starts; it takes the focus then.
    var initialInsertion: Int?
    var model: MacNoteEditorModel?
    var onChange: ((String) -> Void)?
    var onToggleCheck: ((String) -> Void)?
    var onOpen: ((Int) -> Void)?

    @MainActor
    final class Coordinator {
        /// The Markdown the view shows, to tell a change from outside from its own.
        var shown: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MacNoteTextView {
        let view = MacNoteTextView.make()
        apply(to: view, context.coordinator)
        if isEditable, let initialInsertion {
            // The view has no window to take the focus in yet.
            Task { @MainActor [weak view] in
                guard let view, let window = view.window else { return }
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: initialInsertion, length: 0))
                view.scrollRangeToVisible(view.selectedRange())
            }
        }
        return view
    }

    func updateNSView(_ view: MacNoteTextView, context: Context) { apply(to: view, context.coordinator) }

    private func apply(to view: MacNoteTextView, _ coordinator: Coordinator) {
        view.isEditable = isEditable
        view.isSelectable = isSelectable || isEditable
        view.onToggleCheck = onToggleCheck
        view.onOpen = onOpen
        if coordinator.shown != markdown {
            coordinator.shown = markdown
            view.load(markdown)
        }
        view.onChange = { [weak coordinator] markdown in
            guard let coordinator, coordinator.shown != markdown else { return }
            coordinator.shown = markdown
            onChange?(markdown)
        }
        guard let model else { return }
        model.textView = view
        view.onSelectionChange = { [weak model] in model?.refresh() }
        view.onLinkRequest = { [weak model] in model?.linkRequestID += 1 }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MacNoteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < CGFloat.greatestFiniteMagnitude,
              let container = view.textContainer, let layout = view.layoutManager else { return nil }
        // A probe narrower than the view must not stay as its wrap width.
        defer {
            if view.frame.width > 0 {
                container.size = CGSize(width: view.frame.width, height: CGFloat.greatestFiniteMagnitude)
            }
        }
        container.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        // The line after the note's own last break is no line of it.
        let height = layout.usedRect(for: container).height - layout.extraLineFragmentRect.height + view.textContainerInset.height * 2
        return CGSize(width: width, height: max(ceil(height), minimumHeight))
    }
}

// MARK: - Format popovers

/// The link's address and text, shown under the toolbar's link button. Answers nil for Cancel.
struct MacNoteLinkForm: View {
    @State var url: String
    @State var text: String
    let onEnd: ((url: String, text: String)?) -> Void

    init(url: String, text: String, onEnd: @escaping ((url: String, text: String)?) -> Void) {
        _url = State(initialValue: url)
        _text = State(initialValue: text)
        self.onEnd = onEnd
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Link", text: $url, prompt: Text(verbatim: "https://"))
                .accessibilityIdentifier("note.link.url")
            TextField("Text", text: $text)
                .accessibilityIdentifier("note.link.text")
            HStack {
                Spacer()
                Button("Cancel") { onEnd(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("OK") { onEnd((url, text)) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(url.isEmpty && text.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(14)
        .frame(width: 300)
    }
}

/// The Format popover of Notes: character styles on top, then the paragraph styles in their own look.
struct MacNoteStylesPopover: View {
    let model: MacNoteEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                character("bold", .bold, String(localized: "Bold (⌘B)"))
                character("italic", .italic, String(localized: "Italic (⌘I)"))
                character("underline", .underline, String(localized: "Underline (⌘U)"))
                character("strikethrough", .strikethrough, String(localized: "Strikethrough (⇧⌘X)"))
                character("curlybraces", .code, String(localized: "Code"))
            }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                row("Title", .system(size: 22, weight: .bold), .heading(1), "⇧⌘T")
                row("Heading", .system(size: 17, weight: .bold), .heading(2), "⇧⌘H")
                row("Subheading", .system(size: 14, weight: .semibold), .heading(3), "⇧⌘J")
                row("Body", .system(size: 14), .body, "⇧⌘B")
                row("Monostyled", .system(size: 13, design: .monospaced), .code(info: ""), "⇧⌘M")
                row("•  Bulleted List", .system(size: 14), .bullet, "⇧⌘7")
                row("1.  Numbered List", .system(size: 14), .numbered, "⇧⌘9")
                row("❘  Block Quote", .system(size: 14), .quote(1), "⌘'")
            }
            .disabled(model.isInTable)
        }
        .padding(10)
        .frame(width: 250)
    }

    private func character(_ image: String, _ style: MarkdownNote.Style, _ label: String) -> some View {
        let isOn = model.style.contains(style)
        return Button { model.perform { $0.toggle(style) } } label: {
            Image(systemName: image)
                .frame(maxWidth: .infinity, minHeight: 26)
                .foregroundStyle(isOn ? AnyShapeStyle(Color(nsColor: MacNoteStyle.accent)) : AnyShapeStyle(.primary))
                .background(.quaternary.opacity(isOn ? 1 : 0.5), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .macHelp(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func isCurrent(_ kind: MarkdownNote.Kind) -> Bool {
        switch (kind, model.kind) {
        case (.code, .code), (.quote, .quote): true
        case (.heading(3), .heading(let level)): level >= 3
        default: kind == model.kind
        }
    }

    private func row(_ title: LocalizedStringKey, _ font: Font, _ kind: MarkdownNote.Kind, _ keys: String) -> some View {
        MacNoteStyleRow(title: title, font: font, keys: keys, isOn: isCurrent(kind)) {
            model.perform { if kind == .body { $0.setBody() } else { $0.setKind(kind) } }
        }
    }
}

private struct MacNoteStyleRow: View {
    let title: LocalizedStringKey
    let font: Font
    let keys: String
    let isOn: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color(nsColor: MacNoteStyle.accent))
                    .opacity(isOn ? 1 : 0)
                Text(title).font(font)
                Spacer(minLength: 8)
                Text(verbatim: keys).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(isHovering ? 1 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Pages

/// The date over a note's title, as Notes shows it, with the note's place in the database.
struct MacNoteDate: View {
    let date: Date?
    var path = ""

    private var text: String {
        [date?.formatted(date: .long, time: .shortened), path].compactMap(\.self).filter { $0.isEmpty == false }
            .joined(separator: "  ·  ")
    }

    var body: some View {
        if text.isEmpty == false {
            Text(text)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }
}

/// The text of a secure note that is only read: hidden while protected, with check circles that save at once.
struct MacNoteReader: View {
    let entry: KPEntry
    let model: MacEntryDetailModel
    let viewModel: DatabaseViewModel
    let presentation: MacWorkspacePresentation
    let showsSource: Bool

    private var field: MacEntryField? { model.fields.first { $0.kind == .notes } }
    private var canEdit: Bool { DatabaseCommands(session: viewModel).canEditEntry && presentation.freezesWorkspace(viewModel) == false }

    var body: some View {
        if let field {
            switch field.display {
            case .plain(let text): content(text, isSecret: false)
            case .revealed(let text):
                content(text, isSecret: true)
                secretButtons(field, isRevealed: true)
            case .concealed, .verificationCode:
                Text(PasswordVisualStyle.concealedText)
                    .font(.system(size: 14, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(field.concealedAccessibilityLabel)
                secretButtons(field, isRevealed: false)
            }
        } else {
            MacNoteText(markdown: "", minimumHeight: 200, onOpen: { open(at: $0) })
        }
    }

    @ViewBuilder
    private func content(_ text: String, isSecret: Bool) -> some View {
        if showsSource {
            Text(verbatim: text)
                .font(.system(size: 12.5, design: .monospaced))
                .modifier(MacNoteSelection(isEnabled: isSecret == false))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("entry.notes")
        } else {
            MacNoteText(markdown: text, isSelectable: isSecret == false, minimumHeight: 200,
                        onToggleCheck: toggleCheck(of: text, isSecret: isSecret), onOpen: { open(at: $0) })
                .accessibilityIdentifier("entry.notes")
        }
    }

    private func toggleCheck(of text: String, isSecret: Bool) -> ((String) -> Void)? {
        // A field reference is shown by its value, which must not be saved in its place.
        // A save that is still running takes later ticks along, so they need not wait for it.
        guard viewModel.isReadOnly == false, presentation.currentEntryEditor(in: viewModel) == nil,
              isSecret == false, text == entry.notes else { return nil }
        return { save($0) }
    }

    private func secretButtons(_ field: MacEntryField, isRevealed: Bool) -> some View {
        HStack(spacing: 8) {
            Button(isRevealed ? String(localized: "Hide Note") : String(localized: "Show Note")) { _ = model.toggleReveal(.notes) }
                .disabled(model.isAuthenticating)
                .accessibilityIdentifier("entry.protected-field.notes.reveal")
            Button(field.copyLabel) { _ = model.copy(.notes) }
                .accessibilityIdentifier("entry.copy.notes")
        }
        .macNeutralTint()
    }

    private func open(at location: Int) {
        guard canEdit else { return }
        presentation.beginEntryEdit(entryID: entry.id, in: viewModel, insertingAt: location)
    }

    private func save(_ markdown: String) {
        do {
            guard let key = viewModel.sessionKey, let current = viewModel.entry(withID: entry.id) else { return }
            let form = EntryEditViewModel(
                editing: current, sessionKey: key, knownTags: viewModel.tagsInDisplayOrder,
                inheritedTags: viewModel.inheritedTags(forEntryID: current.id), typeOptions: viewModel.entryTypeOptions(for: current)
            )
            form.notes = markdown
            try viewModel.applyEntryEdit(.updateEntry(entryID: current.id, draft: form.entryDraftPayload))
            Task { await viewModel.saveHandlingError() }
        } catch {
            viewModel.presentSaveError(error)
        }
    }
}

private struct MacNoteSelection: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled { content.textSelection(.enabled) } else { content.textSelection(.disabled) }
    }
}
#endif
