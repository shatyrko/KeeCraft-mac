#if os(macOS)
import AppKit
import SwiftUI

extension EntryType {
    /// Whether an entry of this type is a page of text rather than a card of fields.
    var isSecureNote: Bool { builtInID == "builtin:secure-note" }
}

// MARK: - Text

/// What the format bar knows of the note being edited, and its way to change it.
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

// MARK: - Format bar

/// The buttons of the Notes toolbar: styles, checklist, table, link, and the Markdown itself.
struct MacNoteFormatBar: View {
    let model: MacNoteEditorModel
    @Binding var showsSource: Bool
    @State private var showsStyles = false
    @State private var showsLink = false
    @State private var link = LinkForm()

    private struct LinkForm {
        var range = NSRange()
        var url = ""
        var text = ""
    }

    var body: some View {
        HStack(spacing: 2) {
            Group {
                button("textformat", String(localized: "Format"), isOn: showsStyles) { showsStyles.toggle() }
                    .popover(isPresented: $showsStyles, arrowEdge: .bottom) { MacNoteStylesPopover(model: model) }
                    .accessibilityIdentifier("note.format")
                button("checklist", String(localized: "Checklist (⇧⌘L)"), isOn: isChecklist) { model.perform { $0.setKind(.check(false)) } }
                    .disabled(model.isInTable)
                    .accessibilityIdentifier("note.checklist")
                tableButton
                button("link", String(localized: "Link (⌘K)"), isOn: showsLink) { openLink() }
                    .popover(isPresented: $showsLink, arrowEdge: .bottom) { linkForm }
                    .accessibilityIdentifier("note.link")
            }
            .disabled(showsSource)
            Divider().frame(height: 16).padding(.horizontal, 4)
            MacNoteSourceButton(showsSource: $showsSource)
        }
        .padding(.horizontal, 6)
        .frame(height: 32)
        .background(.quaternary.opacity(0.5), in: Capsule())
        .fixedSize()
        .onChange(of: model.linkRequestID) { openLink() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Formatting"))
    }

    private var isChecklist: Bool {
        if case .check = model.kind { return true }
        return false
    }

    private func button(_ image: String, _ label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        MacDetailIconButton(systemImage: image, label: label, isOn: isOn, action: action)
    }

    @ViewBuilder
    private var tableButton: some View {
        if model.isInTable {
            Menu {
                Button("Add Row") { model.perform { $0.changeTable(.addRow) } }
                Button("Add Column") { model.perform { $0.changeTable(.addColumn) } }
                Divider()
                Button("Delete Row") { model.perform { $0.changeTable(.deleteRow) } }
                Button("Delete Column") { model.perform { $0.changeTable(.deleteColumn) } }
                Button("Delete Table") { model.perform { $0.changeTable(.deleteTable) } }
            } label: {
                Image(systemName: "tablecells").foregroundStyle(.tint)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(Text("Table"))
            .accessibilityIdentifier("note.table")
        } else {
            button("tablecells", String(localized: "Table"), isOn: false) { model.perform { $0.insertTable() } }
                .accessibilityIdentifier("note.table")
        }
    }

    private func openLink() {
        guard let selection = model.textView?.linkSelection else { return }
        link = LinkForm(range: selection.range, url: selection.url, text: selection.text)
        showsLink = true
    }

    private var linkForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Link", text: $link.url, prompt: Text(verbatim: "https://"))
                .accessibilityIdentifier("note.link.url")
            TextField("Text", text: $link.text)
                .accessibilityIdentifier("note.link.text")
            HStack {
                Spacer()
                Button("Cancel") { showsLink = false }
                Button("OK") {
                    showsLink = false
                    model.perform { $0.setLink(link.url, text: link.text, in: link.range) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(link.url.isEmpty && link.text.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(14)
        .frame(width: 300)
    }
}

/// Shows the note as the Markdown that is saved.
struct MacNoteSourceButton: View {
    @Binding var showsSource: Bool

    var body: some View {
        MacDetailIconButton(
            systemImage: "chevron.left.forwardslash.chevron.right",
            label: showsSource ? String(localized: "Show Formatted Note") : String(localized: "Show Markdown"), isOn: showsSource
        ) { showsSource.toggle() }
            .accessibilityIdentifier("note.source")
    }
}

/// The Format popover of Notes: character styles on top, then the paragraph styles in their own look.
private struct MacNoteStylesPopover: View {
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

/// The date over a note's title, as Notes shows it.
struct MacNoteDate: View {
    let date: Date?

    var body: some View {
        if let date {
            Text(date.formatted(date: .long, time: .shortened))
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
