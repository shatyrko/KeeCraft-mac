import AppKit
import SwiftUI

/// The unlocked workspace's window toolbar, one per unlocked session. Item
/// identifiers double as the accessibility identifiers the UI tests query.
@MainActor
final class MacWorkspaceToolbar: NSObject, NSToolbarDelegate, NSSearchFieldDelegate {
    static let identifier = NSToolbar.Identifier("MacDatabaseWorkspace")

    enum Item {
        static let toggleSidebar = NSToolbarItem.Identifier("sidebar.left")
        static let readOnly = NSToolbarItem.Identifier("database.read-only-indicator")
        static let add = NSToolbarItem.Identifier("entry-list.add-entry")
        static let addOfType = NSToolbarItem.Identifier("entry-list.add-entry-of-type")
        static let databaseStatus = NSToolbarItem.Identifier("workspace.database-status")
        static let databaseSettings = NSToolbarItem.Identifier("database-details.button")
        static let syncNow = NSToolbarItem.Identifier("database.cloud-sync-now")
        static let lock = NSToolbarItem.Identifier("lock.button")
        static let search = NSToolbarItem.Identifier("workspace.search")
        static let sort = NSToolbarItem.Identifier("entry-list.sort")
        static let noteFormat = NSToolbarItem.Identifier("note.format")
        static let noteChecklist = NSToolbarItem.Identifier("note.checklist")
        static let noteTable = NSToolbarItem.Identifier("note.table")
        static let noteLink = NSToolbarItem.Identifier("note.link")
        static let noteSource = NSToolbarItem.Identifier("note.source")
        static let favorite = NSToolbarItem.Identifier("entry-detail.favorite")
        static let exportNote = NSToolbarItem.Identifier("note.export")
        static let edit = NSToolbarItem.Identifier("entry-detail.edit")
        static let cancelEdit = NSToolbarItem.Identifier("entry-edit.cancel")
        static let saveEdit = NSToolbarItem.Identifier("entry-edit.save")
        static let sidebarSeparator = NSToolbarItem.Identifier("workspace.sidebar-separator")
        static let listSeparator = NSToolbarItem.Identifier("workspace.list-separator")
    }

    /// The layout of Notes: the sidebar toggle at the sidebar's right edge, Sort at the entry list's
    /// left edge and New Entry and its menu of types (the glasses in a read-only database) at its
    /// right one, between the split's tracking separators, and over the detail a note's format buttons, what the entry
    /// or its editor offers, and search at the window's right edge. The status card's line and
    /// buttons join the detail only while the sidebar is hidden.
    static let itemIdentifiers: [NSToolbarItem.Identifier] = [
        .flexibleSpace, Item.toggleSidebar, Item.sidebarSeparator,
        Item.sort, .flexibleSpace, Item.add, Item.addOfType, Item.readOnly, Item.listSeparator,
        Item.noteFormat, Item.noteChecklist, Item.noteTable, Item.noteLink, Item.noteSource, .flexibleSpace,
        Item.databaseStatus, Item.databaseSettings, Item.syncNow, Item.lock,
        Item.favorite, Item.exportNote, Item.edit, Item.cancelEdit, Item.saveEdit, Item.search,
    ]
    static let statusItemIdentifiers: [NSToolbarItem.Identifier] = [
        Item.databaseStatus, Item.databaseSettings, Item.syncNow, Item.lock,
    ]

    let session: DatabaseViewModel
    let toolbar = NSToolbar(identifier: MacWorkspaceToolbar.identifier)
    let searchItem = NSSearchToolbarItem(itemIdentifier: Item.search)
    let statusLineView = MacStatusLineView()
    static let readOnlyTint = MacStatusPalette.warning
    let noteExporter: MacNoteExporter
    private let entryObservation = MacObservation()
    private var popover: NSPopover?
    /// The note whose ⌘K requests are followed, and the last one seen.
    private var linkRequest: (model: ObjectIdentifier, id: Int)?
    private var isEditingNote = false
    /// Whether the detail shows a secure note or its editor, and which entry it is.
    private(set) var showsNote = false
    private var shownEntryID: UUID?
    /// The toolbar would stretch the field over the room the entry's buttons leave.
    private lazy var searchFieldLimit = searchItem.searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 220)
    private(set) var items: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private let presentation: MacWorkspacePresentation
    private let observation = MacObservation()
    private var controls: [NSControl] = []
    private weak var detailPane: NSView?
    private var detailFrameObserver: NSObjectProtocol?
    private var isSidebarCollapsed = false

    /// `splitView` is the workspace split whose dividers the separators track; `sortButton` the entry list's.
    init(session: DatabaseViewModel, presentation: MacWorkspacePresentation, splitView: NSSplitView, sortButton: NSPopUpButton) {
        self.session = session
        self.presentation = presentation
        noteExporter = MacNoteExporter(session: session)
        super.init()
        makeItems(splitView: splitView, sortButton: sortButton)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        observation.start(reading: { [weak self] in
            self?.readState()
        }, onChange: { [weak self] state in
            guard let state else { return }
            self?.apply(state)
        })
        // Apart from the rest: it reads the form, which changes with every key.
        entryObservation.start(reading: { [weak self] in
            self?.readEntryState()
        }, onChange: { [weak self] state in
            guard let state else { return }
            self?.apply(state)
        })
    }

    isolated deinit {
        detailFrameObserver.map(NotificationCenter.default.removeObserver)
    }

    /// The toolbar's buttons after the search field, in toolbar order, for the window's key-view loop.
    var keyViewButtons: [NSView] {
        Self.itemIdentifiers.filter { $0 != Item.search }.compactMap { items[$0]?.view as? NSButton }
    }

    func focusSearch() {
        if toolbar.isVisible == false { toolbar.isVisible = true }
        searchItem.beginSearchInteraction()
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.itemIdentifiers }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { Self.itemIdentifiers }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        items[itemIdentifier]
    }

    func toolbarWillAddItem(_ notification: Notification) {
        // The toolbar makes its spaces itself, after a saved hidden sidebar was already applied.
        Task { @MainActor [weak self] in self?.updateSidebarSpace() }
    }

    /// With the sidebar hidden, the toggle follows the window controls.
    private func updateSidebarSpace() {
        guard let space = toolbar.items.first, space.itemIdentifier == .flexibleSpace else { return }
        if space.isHidden != isSidebarCollapsed { space.isHidden = isSidebarCollapsed }
    }

    // MARK: - Search

    func controlTextDidChange(_ notification: Notification) {
        pushSearchText()
    }

    @objc private func searchFieldDidChange(_ sender: NSSearchField) {
        pushSearchText()
    }

    private func pushSearchText() {
        let text = searchItem.searchField.stringValue
        if finder.isInNote {
            finder.search(text)
        } else if session.searchText != text {
            session.searchText = text
        }
    }

    /// Return goes through the note's matches.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard finder.isInNote, selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        finder.step(by: NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
        return true
    }

    /// ⌥⌘F: the entries, wherever the user is.
    func focusEntrySearch() {
        finder.leave()
        showSearchText()
        focusSearch()
    }

    private var finder: MacNoteFinder { presentation.noteFinder }

    /// The field shows the search of the place it works in.
    private func showSearchText() {
        let text = finder.isInNote ? finder.query : session.searchText
        if searchItem.searchField.stringValue != text { searchItem.searchField.stringValue = text }
        let prompt = finder.isInNote ? String(localized: "Search in Note") : String(localized: "Search")
        if searchItem.searchField.placeholderString != prompt { searchItem.searchField.placeholderString = prompt }
        let label = finder.isInNote ? prompt : String(localized: "Search \(session.databaseDisplayName)")
        if searchItem.searchField.accessibilityLabel() != label { searchItem.searchField.setAccessibilityLabel(label) }
    }

    // MARK: - State

    private struct State {
        var isSaving: Bool
        var isFrozen: Bool
        var isReadOnly: Bool
        var status: MacDatabaseStatus
        var isSidebarCollapsed: Bool
        var canNewEntry: Bool
        var searchText: String
        var isInNote: Bool
        var databaseName: String
    }

    private func readState() -> State {
        let commands = DatabaseCommands(session: session, openEditor: presentation.openEditor(in: session))
        return State(
            isSaving: session.isSaving,
            isFrozen: presentation.freezesWorkspace(session),
            isReadOnly: session.isReadOnly,
            status: MacDatabaseStatus.make(session: session, presentation: presentation),
            isSidebarCollapsed: presentation.isSidebarCollapsed,
            canNewEntry: commands.canNewEntry,
            searchText: finder.isInNote ? finder.query : session.searchText,
            isInNote: finder.isInNote,
            databaseName: session.databaseDisplayName
        )
    }

    private func apply(_ state: State) {
        for control in controls { control.isEnabled = state.isSaving == false }
        // Search stays on under an open editor: the list follows it, and the editor keeps its place.
        searchItem.searchField.isEnabled = state.isSaving == false
        enable(Item.add, state.canNewEntry && state.isFrozen == false)
        enable(Item.addOfType, state.canNewEntry && state.isFrozen == false)
        enable(Item.databaseSettings, state.status.canShowSettings)
        enable(Item.syncNow, state.status.canSyncNow)
        enable(Item.lock, state.status.canLock)
        for identifier in Self.statusItemIdentifiers { items[identifier]?.isHidden = state.isSidebarCollapsed == false }
        isSidebarCollapsed = state.isSidebarCollapsed
        updateSidebarSpace()
        updateSearchFieldWidth()
        if state.status.offersSyncNow == false { items[Item.syncNow]?.isHidden = true }
        statusLineView.update(state.status.line, short: true)
        items[Item.readOnly]?.isHidden = state.isReadOnly == false
        items[Item.add]?.isHidden = state.isReadOnly
        items[Item.addOfType]?.isHidden = state.isReadOnly
        updateSidebarToggle(isSidebarCollapsed: state.isSidebarCollapsed)
        showSearchText()
    }

    /// The search field leaves the detail column room for the entry's buttons (a note's format
    /// buttons and, with the sidebar hidden, the status and its buttons too), so it stays a field
    /// in a narrow column.
    static func searchFieldWidth(detailWidth: CGFloat, isSidebarCollapsed: Bool, isEditingNote: Bool = false) -> CGFloat {
        let neighbours: CGFloat = 190 + (isSidebarCollapsed ? 140 : 0) + (isEditingNote ? 120 : 0)
        return min(max(detailWidth - neighbours, 140), 220)
    }

    private func updateSearchFieldWidth() {
        let width = Self.searchFieldWidth(detailWidth: detailPane?.frame.width ?? 440, isSidebarCollapsed: isSidebarCollapsed,
                                          isEditingNote: isEditingNote)
        if searchItem.preferredWidthForSearchField != width { searchItem.preferredWidthForSearchField = width }
        if searchFieldLimit.isActive == false { searchFieldLimit.isActive = true }
    }

    static func sidebarToggleLabel(isSidebarCollapsed: Bool) -> String {
        isSidebarCollapsed ? String(localized: "Show Sidebar") : String(localized: "Hide Sidebar")
    }

    private func updateSidebarToggle(isSidebarCollapsed: Bool) {
        guard let item = items[Item.toggleSidebar] else { return }
        let label = Self.sidebarToggleLabel(isSidebarCollapsed: isSidebarCollapsed)
        guard item.label != label else { return }
        item.label = label
        item.toolTip = label
        item.menuFormRepresentation?.title = label
        item.view?.toolTip = label
        item.view?.setAccessibilityLabel(label)
    }

    private func enable(_ identifier: NSToolbarItem.Identifier, _ isEnabled: Bool) {
        (items[identifier]?.view as? NSControl)?.isEnabled = isEnabled
        items[identifier]?.menuFormRepresentation?.isEnabled = isEnabled
    }

    // MARK: - Actions

    private var statusActions: MacDatabaseStatusActions {
        MacDatabaseStatusActions(session: session, presentation: presentation)
    }

    @objc private func lockDatabase(_ sender: Any?) { statusActions.lock() }
    @objc private func newEntry(_ sender: Any?) {
        DatabaseCommands(session: session, openEditor: presentation.openEditor(in: session)).newEntry()
    }
    @objc private func showNewEntryMenu(_ sender: Any?) {
        guard let button = items[Item.addOfType]?.view, button.window != nil else { return }
        newEntryMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 6 : -6), in: button)
    }

    func newEntryMenu() -> NSMenu {
        let menu = NSMenu()
        MacEntryTypeMenu.fill(menu, session: session, action: #selector(newEntryOfType(_:)), target: self)
        menu.addItem(.separator())
        let manage = NSMenuItem(title: String(localized: "Manage Types…"), action: #selector(manageTypes(_:)), keyEquivalent: "")
        manage.target = self
        menu.addItem(manage)
        return menu
    }

    private var workspaceCommands: MacWorkspaceCommands {
        MacWorkspaceCommands(session: session, presentation: presentation)
    }

    @objc private func newEntryOfType(_ sender: NSMenuItem) {
        guard let type = sender.entryType(in: session) else { return }
        workspaceCommands.newEntry(ofType: type)
    }
    @objc private func manageTypes(_ sender: Any?) { workspaceCommands.manageTypes() }
    @objc private func showDatabaseSettings(_ sender: Any?) { statusActions.showSettings() }
    @objc private func syncCloudNow(_ sender: Any?) { statusActions.syncNow() }

    @objc private func explainReadOnly(_ sender: Any?) { statusActions.explainReadOnly(from: toolbarWindow) }

    private var toolbarWindow: NSWindow? {
        items.values.lazy.compactMap { $0.view?.window }.first ?? NSApp.keyWindow
    }

    // MARK: - The entry and its editor

    /// What the buttons over the detail show: the open editor's, or the selected entry's.
    private struct EntryState {
        var editor: MacEntryEditorSession?
        var entryID: UUID?
        var isNote = false
        var canFormat = false
        var isChecklist = false
        var isInTable = false
        var linkRequestID = 0
        var showsSource = false
        var isCreating = false
        var canSave = false
        var canCancel = false
        var showsEntry = false
        var isFavorite = false
        var canFavorite = false
        var favoriteTitle = ""
        var canEdit = false
        var isReadOnly = false
        var canExport = false
    }

    private func readEntryState() -> EntryState {
        var state = EntryState()
        state.showsSource = presentation.showsNoteSource
        if let editor = presentation.currentEntryEditor(in: session) {
            state.editor = editor
            state.isNote = editor.form.entryType?.isSecureNote == true
            if case .edit(let entryID) = editor.form.mode { state.entryID = entryID }
            state.isCreating = editor.isEditingExistingEntry == false
            state.canSave = editor.canSave
            state.canCancel = editor.coordinator.isSavingInProgress == false
            guard state.isNote else { return state }
            let note = editor.noteModel
            state.canFormat = state.canCancel && state.showsSource == false && editor.masks(.notes) == false
            if case .check = note.kind { state.isChecklist = true }
            state.isInTable = note.isInTable
            state.linkRequestID = note.linkRequestID
            return state
        }
        guard session.state == .unlocked, let entryID = session.workspace.commandEntryID,
              let entry = session.entry(withID: entryID) else { return state }
        let actions = EntryRowActions(entry: entry, session: session)
        state.showsEntry = true
        state.entryID = entryID
        state.isNote = session.entryType(of: entry)?.isSecureNote == true
        state.isFavorite = entry.isFavorite
        state.canFavorite = actions.canFavorite && session.isSaving == false
        state.favoriteTitle = actions.favoriteTitle
        state.isReadOnly = session.isReadOnly
        state.canEdit = DatabaseCommands(session: session).canEditEntry && session.isSaving == false
        state.canExport = entry.notes.isEmpty == false && noteExporter.isExporting == false
        return state
    }

    private func apply(_ state: EntryState) {
        let isEditing = state.editor != nil
        let isNoteEditor = isEditing && state.isNote
        if showsNote != state.isNote || shownEntryID != state.entryID { finder.leave() }
        showsNote = state.isNote
        shownEntryID = state.entryID
        // The page and the editor, formatted or not, are different views of the same text.
        finder.refresh()
        for identifier in [Item.noteFormat, Item.noteChecklist, Item.noteTable, Item.noteLink] {
            show(identifier, isNoteEditor)
            enable(identifier, state.canFormat)
        }
        enable(Item.noteChecklist, state.canFormat && state.isInTable == false)
        setSymbol(Item.noteChecklist, "checklist", isOn: state.isChecklist)
        setSymbol(Item.noteTable, "tablecells", isOn: state.isInTable)
        show(Item.noteSource, state.isNote)
        setSymbol(Item.noteSource, "chevron.left.forwardslash.chevron.right", isOn: state.showsSource)
        setLabel(Item.noteSource, state.showsSource ? String(localized: "Show Formatted Note") : String(localized: "Show Markdown"))

        // A read-only database shows the star of a favorite only.
        show(Item.favorite, state.showsEntry && (state.isReadOnly == false || state.isFavorite))
        enable(Item.favorite, state.canFavorite)
        setSymbol(Item.favorite, state.isFavorite ? "star.fill" : "star", isOn: state.isFavorite, tint: .systemYellow)
        setLabel(Item.favorite, state.favoriteTitle)
        show(Item.exportNote, state.showsEntry && state.isNote)
        enable(Item.exportNote, state.canExport)
        show(Item.edit, state.showsEntry && state.isReadOnly == false)
        enable(Item.edit, state.canEdit)

        show(Item.cancelEdit, isEditing)
        enable(Item.cancelEdit, state.canCancel)
        show(Item.saveEdit, isEditing)
        enable(Item.saveEdit, state.canSave)
        setLabel(Item.saveEdit, state.isCreating ? String(localized: "Create") : String(localized: "Save"), keys: "⌘S")

        if isEditingNote != isNoteEditor {
            isEditingNote = isNoteEditor
            updateSearchFieldWidth()
        }
        if isNoteEditor == false { popover?.close() }
        followLinkRequests(of: isNoteEditor ? state.editor?.noteModel : nil, id: state.linkRequestID)
    }

    private func followLinkRequests(of model: MacNoteEditorModel?, id: Int) {
        guard let model else { linkRequest = nil; return }
        let previous = linkRequest
        linkRequest = (ObjectIdentifier(model), id)
        if let previous, previous.model == ObjectIdentifier(model), previous.id != id { showLinkForm(nil) }
    }

    private func show(_ identifier: NSToolbarItem.Identifier, _ isShown: Bool) {
        guard let item = items[identifier], item.isHidden == isShown else { return }
        item.isHidden = isShown == false
    }

    /// Toolbar glass ignores contentTintColor, so the colour goes into the symbol.
    private func setSymbol(_ identifier: NSToolbarItem.Identifier, _ symbol: String, isOn: Bool, tint: NSColor = .controlAccentColor) {
        guard let button = items[identifier]?.view as? NSButton else { return }
        let state = "\(symbol) \(isOn)"
        guard button.identifier?.rawValue != state else { return }
        button.identifier = NSUserInterfaceItemIdentifier(state)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: button.accessibilityLabel())
        button.image = isOn ? image?.withSymbolConfiguration(.init(paletteColors: [tint])) : image
        button.setAccessibilitySelected(isOn)
    }

    private func setLabel(_ identifier: NSToolbarItem.Identifier, _ label: String, keys: String? = nil) {
        guard let item = items[identifier], item.label != label else { return }
        let help = keys.map { "\(label) (\($0))" } ?? label
        item.label = label
        item.toolTip = help
        item.menuFormRepresentation?.title = label
        item.view?.toolTip = help
        item.view?.setAccessibilityLabel(label)
    }

    private func makeEntryItems() {
        func add(_ identifier: NSToolbarItem.Identifier, _ symbol: String, _ label: String, _ action: Selector) {
            addButton(identifier, symbol: symbol, label: label, target: self, action: action, followsSaving: false)
        }
        add(Item.noteFormat, "textformat", String(localized: "Format"), #selector(showNoteStyles(_:)))
        add(Item.noteChecklist, "checklist", String(localized: "Checklist (⇧⌘L)"), #selector(makeChecklist(_:)))
        add(Item.noteTable, "tablecells", String(localized: "Table"), #selector(insertOrChangeTable(_:)))
        add(Item.noteLink, "link", String(localized: "Link (⌘K)"), #selector(showLinkForm(_:)))
        add(Item.noteSource, "chevron.left.forwardslash.chevron.right", String(localized: "Show Markdown"), #selector(toggleNoteSource(_:)))
        add(Item.favorite, "star", String(localized: "Favorite"), #selector(toggleFavorite(_:)))
        add(Item.exportNote, "square.and.arrow.up", String(localized: "Export Note"), #selector(showExportMenu(_:)))
        // The word, as in Contacts and Passwords: a pencil alone does not say what it does.
        let edit = addButton(Item.edit, symbol: "pencil", label: String(localized: "Edit"), target: self,
                             action: #selector(editEntry(_:)), followsSaving: false)
        edit.image = nil
        edit.title = String(localized: "Edit")
        edit.imagePosition = .noImage
        add(Item.cancelEdit, "xmark", String(localized: "Cancel"), #selector(cancelEdit(_:)))
        add(Item.saveEdit, "checkmark", String(localized: "Save"), #selector(saveEdit(_:)))
        for identifier in [Item.edit, Item.cancelEdit, Item.saveEdit] { items[identifier]?.visibilityPriority = .high }
        // The one button that stands out, as a confirming button does in the system's own toolbars.
        if #available(macOS 26.0, *) { items[Item.saveEdit]?.style = .prominent }
    }

    private var editor: MacEntryEditorSession? { presentation.currentEntryEditor(in: session) }
    private var selectedEntry: KPEntry? {
        editor == nil ? session.workspace.commandEntryID.flatMap { session.entry(withID: $0) } : nil
    }

    @objc private func editEntry(_ sender: Any?) { presentation.beginSelectedEntryEdit(in: session) }
    @objc private func cancelEdit(_ sender: Any?) { editor?.cancel() }
    @objc private func saveEdit(_ sender: Any?) { presentation.saveEntryEditor() }
    @objc private func toggleNoteSource(_ sender: Any?) { presentation.showsNoteSource.toggle() }
    @objc private func toggleFavorite(_ sender: Any?) {
        guard let selectedEntry else { return }
        EntryRowActions(entry: selectedEntry, session: session).toggleFavorite()
    }
    @objc private func makeChecklist(_ sender: Any?) { editor?.noteModel.perform { $0.setKind(.check(false)) } }

    @objc private func showNoteStyles(_ sender: Any?) {
        guard let editor else { return }
        present(MacNoteStylesPopover(model: editor.noteModel), from: Item.noteFormat)
    }

    @objc private func showLinkForm(_ sender: Any?) {
        guard let model = editor?.noteModel, let selection = model.textView?.linkSelection else { return }
        present(MacNoteLinkForm(url: selection.url, text: selection.text) { [weak self] link in
            self?.popover?.close()
            guard let link else { return model.focus() }
            model.perform { $0.setLink(link.url, text: link.text, in: selection.range) }
        }, from: Item.noteLink)
    }

    func closePopover() { popover?.close() }

    private func present(_ content: some View, from identifier: NSToolbarItem.Identifier) {
        popover?.close()
        guard let item = items[identifier], item.isHidden == false, toolbar.isVisible else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        let hosting = NSHostingController(rootView: content.modifier(MacHostingAppearance()))
        // Its size is known before it is placed: one that shrinks later keeps its lower edge and
        // hangs in the air, away from the button.
        hosting.sizingOptions = []
        popover.contentViewController = hosting
        popover.contentSize = hosting.sizeThatFits(in: NSSize(width: 1000, height: 1000))
        if let button = item.view, button.window != nil {
            // The item itself would be anchored at the toolbar's lower edge, a gap below its button.
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: button.isFlipped ? .maxY : .minY)
        } else {
            popover.show(relativeTo: item)
        }
        self.popover = popover
    }

    @objc private func insertOrChangeTable(_ sender: Any?) {
        guard let model = editor?.noteModel else { return }
        guard model.isInTable else { return model.perform { $0.insertTable() } }
        let menu = NSMenu()
        for (title, change) in Self.tableChanges {
            guard let change else { menu.addItem(.separator()); continue }
            menu.addItem(MacActionMenuItem(title: title) { model.perform { $0.changeTable(change) } })
        }
        popUp(menu, from: Item.noteTable)
    }

    private static let tableChanges: [(String, MacNoteTextView.TableChange?)] = [
        (String(localized: "Add Row"), .addRow), (String(localized: "Add Column"), .addColumn), ("", nil),
        (String(localized: "Delete Row"), .deleteRow), (String(localized: "Delete Column"), .deleteColumn),
        (String(localized: "Delete Table"), .deleteTable),
    ]

    @objc private func showExportMenu(_ sender: Any?) {
        let menu = NSMenu()
        for format in MacNoteExportFormat.allCases {
            menu.addItem(MacActionMenuItem(title: format.commandTitle) { [weak self] in self?.exportNote(as: format) })
        }
        popUp(menu, from: Item.exportNote)
    }

    private func popUp(_ menu: NSMenu, from identifier: NSToolbarItem.Identifier) {
        guard let button = items[identifier]?.view, button.window != nil else {
            // From the overflow menu there is no button to hang from.
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY + 6 : -6), in: button)
    }

    var canExportNote: Bool {
        guard session.state == .unlocked, let entry = selectedEntry, entry.notes.isEmpty == false else { return false }
        return session.entryType(of: entry)?.isSecureNote == true && noteExporter.isExporting == false
    }

    func exportNote(as format: MacNoteExportFormat) {
        guard canExportNote, let entry = selectedEntry else { return }
        noteExporter.export(entry, as: format, from: toolbarWindow)
    }

    // MARK: - Items

    private func makeItems(splitView: NSSplitView, sortButton: NSPopUpButton) {
        items[Item.sidebarSeparator] = NSTrackingSeparatorToolbarItem(
            identifier: Item.sidebarSeparator, splitView: splitView, dividerIndex: 0)
        items[Item.listSeparator] = NSTrackingSeparatorToolbarItem(
            identifier: Item.listSeparator, splitView: splitView, dividerIndex: 1)
        addButton(Item.toggleSidebar, symbol: "sidebar.left", label: Self.sidebarToggleLabel(isSidebarCollapsed: false),
                  target: nil, action: #selector(NSSplitViewController.toggleSidebar(_:)))

        let statusItem = NSToolbarItem(itemIdentifier: Item.databaseStatus)
        // The toolbar draws its item background to the view's edges.
        statusLineView.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        statusItem.view = statusLineView
        // Plain text beside the buttons' shared background (SidebarHidden board).
        statusItem.isBordered = false
        statusItem.label = String(localized: "Status")
        statusLineView.setAccessibilityIdentifier(Item.databaseStatus.rawValue)
        items[Item.databaseStatus] = statusItem
        addButton(Item.databaseSettings, symbol: "gearshape", label: String(localized: "Database Settings"),
                  target: self, action: #selector(showDatabaseSettings(_:)))
        addButton(Item.syncNow, symbol: "arrow.triangle.2.circlepath", label: String(localized: "Sync Now"),
                  target: self, action: #selector(syncCloudNow(_:)))
        addButton(Item.lock, symbol: "lock.fill", label: String(localized: "Lock Database"),
                  target: self, action: #selector(lockDatabase(_:)))

        let readOnly = addButton(Item.readOnly, symbol: "eyeglasses", label: String(localized: "Read-only database"),
                                 target: self, action: #selector(explainReadOnly(_:)))
        // Toolbar glass ignores contentTintColor, so the colour goes into the symbol.
        readOnly.image = readOnly.image?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(paletteColors: [Self.readOnlyTint]))
        readOnly.contentTintColor = Self.readOnlyTint

        addButton(Item.add, symbol: "plus", label: String(localized: "New Entry"),
                  target: self, action: #selector(newEntry(_:)))
        addButton(Item.addOfType, symbol: "chevron.down", label: String(localized: "New Entry of Type"),
                  target: self, action: #selector(showNewEntryMenu(_:)))

        searchItem.label = String(localized: "Search")
        detailPane = splitView.arrangedSubviews.count > 2 ? splitView.arrangedSubviews[2] : nil
        detailPane?.postsFrameChangedNotifications = true
        if let detailPane {
            detailFrameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: detailPane, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateSearchFieldWidth()
                }
            }
        }
        let sortLabel = String(localized: "Sort")
        let sortMenuForm = NSMenuItem(title: sortLabel, action: nil, keyEquivalent: "")
        addItem(Item.sort, view: sortButton, label: sortLabel, menuForm: sortMenuForm)
        makeEntryItems()

        searchItem.searchField.placeholderString = String(localized: "Search")
        searchItem.searchField.toolTip = String(localized: "Finds text in all fields except passwords and protected custom fields. To search one field: user:, title:, url:, notes:, tag:, group:, field:. Also is:expired, is:favorite, has:code. A minus in front leaves matches out.")
        searchItem.searchField.delegate = self
        searchItem.searchField.target = self
        searchItem.searchField.action = #selector(searchFieldDidChange(_:))
        items[Item.search] = searchItem
    }

    @discardableResult
    private func addButton(
        _ identifier: NSToolbarItem.Identifier,
        symbol: String,
        label: String,
        target: AnyObject?,
        action: Selector,
        followsSaving: Bool = true
    ) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: target, action: action)
        button.bezelStyle = .toolbar
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier.rawValue)
        let menuForm = NSMenuItem(title: label, action: action, keyEquivalent: "")
        menuForm.target = target
        addItem(identifier, view: button, label: label, menuForm: menuForm)
        if followsSaving { controls.append(button) }
        return button
    }

    private func addItem(_ identifier: NSToolbarItem.Identifier, view: NSView, label: String, menuForm: NSMenuItem) {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.view = view
        item.label = label
        item.toolTip = label
        item.menuFormRepresentation = menuForm
        items[identifier] = item
    }
}

/// A menu item that runs a closure.
@MainActor
final class MacActionMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, run: @escaping @MainActor () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runClosure(_:)), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Not `perform(_:)`: that is `performSelector:`, which would take the sender for a selector.
    @objc private func runClosure(_ sender: Any?) { run() }
}
