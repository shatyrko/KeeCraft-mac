#if os(macOS)
import AppKit
import XCTest
@testable import KeeForge

@MainActor
final class MacWorkspaceToolbarTests: XCTestCase {
    func testItemsKeepTheWorkspaceToolbarIdentifiersLabelsAndOrder() async throws {
        let (toolbar, window, splitView) = try await makeToolbarAndSplitView()
        defer { window.close() }
        XCTAssertEqual(toolbar.toolbar.items.map(\.itemIdentifier.rawValue), [
            NSToolbarItem.Identifier.flexibleSpace.rawValue, "sidebar.left", "workspace.sidebar-separator",
            "entry-list.sort", NSToolbarItem.Identifier.flexibleSpace.rawValue,
            "entry-list.add-entry", "entry-list.add-entry-of-type", "database.read-only-indicator", "workspace.list-separator",
            "note.format", "note.checklist", "note.table", "note.link", "note.source",
            NSToolbarItem.Identifier.flexibleSpace.rawValue, "workspace.database-status",
            "database-details.button", "database.cloud-sync-now", "lock.button",
            "entry-detail.favorite", "note.export", "entry-detail.edit", "entry-edit.cancel", "entry-edit.save", "workspace.search",
        ])
        let statusInsets = toolbar.statusLineView.edgeInsets
        XCTAssertGreaterThanOrEqual(min(statusInsets.left, statusInsets.right), 8,
                                    "The status text keeps clear of the item's rounded background")
        XCTAssertNil(toolbar.items[NSToolbarItem.Identifier("settings.button")], "App Settings is ⌘, and the app menu")
        let separators = [MacWorkspaceToolbar.Item.sidebarSeparator, MacWorkspaceToolbar.Item.listSeparator]
            .compactMap { toolbar.items[$0] as? NSTrackingSeparatorToolbarItem }
        XCTAssertEqual(separators.map(\.dividerIndex), [0, 1], "New Entry sits over the entry list, search over the detail")
        XCTAssertTrue(separators.allSatisfy { $0.splitView === splitView })
        XCTAssertTrue(toolbar.items[MacWorkspaceToolbar.Item.sort]?.view is NSPopUpButton, "The entry list's own Sort menu")
        XCTAssertEqual((toolbar.items[MacWorkspaceToolbar.Item.edit]?.view as? NSButton)?.title, localized("Edit"), "A word, not a pencil")
        let labels = [
            "sidebar.left": "Hide Sidebar", "lock.button": "Lock Database",
            "database.read-only-indicator": "Read-only database", "entry-list.add-entry": "New Entry",
            "entry-list.add-entry-of-type": "New Entry of Type",
            "database-details.button": "Database Settings", "database.cloud-sync-now": "Sync Now",
        ]
        for (identifier, label) in labels {
            let item = try XCTUnwrap(toolbar.items[NSToolbarItem.Identifier(identifier)], identifier)
            XCTAssertEqual(item.label, localized(label), identifier)
            XCTAssertEqual(item.toolTip, localized(label), identifier)
            XCTAssertEqual(item.view?.accessibilityIdentifier(), identifier)
            XCTAssertEqual(item.view?.accessibilityLabel(), localized(label), identifier)
            XCTAssertEqual(item.view?.toolTip, localized(label), identifier)
            XCTAssertEqual(item.menuFormRepresentation?.title, localized(label), identifier)
            XCTAssertFalse(item.isNavigational, identifier)
        }
        XCTAssertEqual(toolbar.searchItem.searchField.placeholderString, String(localized: "Search"))
        XCTAssertNotEqual(toolbar.session.databaseDisplayName, "")
        XCTAssertFalse(toolbar.toolbar.allowsUserCustomization)
    }

    func testSearchFieldAndSessionTextAreBoundBothWays() async throws {
        let (toolbar, window) = try await makeToolbar()
        defer { window.close() }
        let field = toolbar.searchItem.searchField
        toolbar.session.searchText = "GitHub"
        await Task { @MainActor in }.value
        XCTAssertEqual(field.stringValue, "GitHub")
        field.stringValue = "Work"
        toolbar.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        XCTAssertEqual(toolbar.session.searchText, "Work")
        await Task { @MainActor in }.value
        XCTAssertEqual(field.stringValue, "Work")
    }

    func testItemStateFollowsWritabilityAndDatabaseCommands() async throws {
        for readOnly in [false, true] {
            let (toolbar, window) = try await makeToolbar(readOnly: readOnly)
            defer { window.close() }
            let session = toolbar.session
            XCTAssertEqual(toolbar.items[MacWorkspaceToolbar.Item.add]?.isHidden, readOnly)
            XCTAssertEqual(toolbar.items[MacWorkspaceToolbar.Item.readOnly]?.isHidden, !readOnly)
            session.workspace.selectedEntryID = try XCTUnwrap(session.rootGroup?.allEntries.first).id
            await Task { @MainActor in }.value
            let commands = DatabaseCommands(session: session)
            XCTAssertEqual((toolbar.items[MacWorkspaceToolbar.Item.add]?.view as? NSControl)?.isEnabled, commands.canNewEntry)
        }
    }

    func testTheInlineEditorDisablesNewEntryButKeepsSearchAndLock() async throws {
        let presentation = MacWorkspacePresentation()
        let (toolbar, window, _) = try await makeToolbarAndSplitView(presentation: presentation)
        defer { window.close() }
        let session = toolbar.session
        let add = try XCTUnwrap(toolbar.items[MacWorkspaceToolbar.Item.add]?.view as? NSControl)
        let lock = try XCTUnwrap(toolbar.items[MacWorkspaceToolbar.Item.lock]?.view as? NSControl)
        presentation.beginNewEntry(in: session)
        await Task { @MainActor in }.value
        XCTAssertTrue(toolbar.searchItem.searchField.isEnabled, "The list follows it and the editor keeps its place")
        XCTAssertFalse(add.isEnabled)
        XCTAssertTrue(lock.isEnabled, "Lock stays: it asks the editor first")

        presentation.closeEntryEditor()
        await Task { @MainActor in }.value
        XCTAssertTrue(toolbar.searchItem.searchField.isEnabled)
        XCTAssertTrue(add.isEnabled)
    }

    func testTheStatusItemsShowOnlyWhileTheSidebarIsHidden() async throws {
        let presentation = MacWorkspacePresentation()
        let (toolbar, window, _) = try await makeToolbarAndSplitView(presentation: presentation)
        defer { window.close() }
        let statusItems = MacWorkspaceToolbar.statusItemIdentifiers.compactMap { toolbar.items[$0] }
        XCTAssertEqual(statusItems.count, 4)
        XCTAssertTrue(statusItems.allSatisfy(\.isHidden), "The sidebar's card has them")

        presentation.isSidebarCollapsed = true
        await Task { @MainActor in }.value
        XCTAssertFalse(toolbar.items[MacWorkspaceToolbar.Item.databaseStatus]?.isHidden ?? true)
        XCTAssertFalse(toolbar.items[MacWorkspaceToolbar.Item.databaseSettings]?.isHidden ?? true)
        XCTAssertFalse(toolbar.items[MacWorkspaceToolbar.Item.lock]?.isHidden ?? true)
        XCTAssertEqual(toolbar.items[MacWorkspaceToolbar.Item.syncNow]?.isHidden, true, "A local database has no Sync Now")
        XCTAssertEqual(toolbar.statusLineView.textField.stringValue, String(localized: "On This Mac"))
        XCTAssertEqual(toolbar.statusLineView.accessibilityIdentifier(), "workspace.database-status")
        XCTAssertEqual((toolbar.items[MacWorkspaceToolbar.Item.lock]?.view as? NSControl)?.isEnabled,
                       DatabaseCommands(session: toolbar.session).canLock)

        (toolbar.items[MacWorkspaceToolbar.Item.databaseSettings]?.view as? NSButton)?.performClick(nil)
        XCTAssertTrue(presentation.isShowingDatabaseDetails)

        presentation.isSidebarCollapsed = false
        await Task { @MainActor in }.value
        XCTAssertTrue(statusItems.allSatisfy(\.isHidden))
    }

    func testHidingTheSidebarFlipsTheToggleAndMovesItToTheWindowControls() async throws {
        let presentation = MacWorkspacePresentation()
        let (toolbar, window, _) = try await makeToolbarAndSplitView(presentation: presentation)
        defer { window.close() }
        let field = toolbar.searchItem.searchField
        let fullName = String(localized: "Search \(toolbar.session.databaseDisplayName)")
        let toggle = try XCTUnwrap(toolbar.items[MacWorkspaceToolbar.Item.toggleSidebar])
        await Task { @MainActor in }.value
        let space = try XCTUnwrap(toolbar.toolbar.items.first)
        XCTAssertEqual(space.itemIdentifier, .flexibleSpace)
        XCTAssertFalse(space.isHidden, "The toggle is at the sidebar's right edge")
        XCTAssertEqual(field.placeholderString, String(localized: "Search"))
        XCTAssertEqual(field.accessibilityLabel(), fullName, "The label names the database")
        XCTAssertEqual(toggle.toolTip, String(localized: "Hide Sidebar"))

        presentation.isSidebarCollapsed = true
        await Task { @MainActor in }.value
        XCTAssertTrue(space.isHidden, "The toggle is beside the window controls")
        XCTAssertEqual(field.placeholderString, String(localized: "Search"))
        XCTAssertEqual(field.accessibilityLabel(), fullName, "The label still names the database")
        for title in [toggle.label, toggle.toolTip, toggle.view?.toolTip, toggle.view?.accessibilityLabel(),
                      toggle.menuFormRepresentation?.title] {
            XCTAssertEqual(title, String(localized: "Show Sidebar"))
        }

        presentation.isSidebarCollapsed = false
        await Task { @MainActor in }.value
        XCTAssertFalse(space.isHidden)
        XCTAssertEqual(toggle.toolTip, String(localized: "Hide Sidebar"))
    }

    func testTheSearchFieldFitsTheDetailAndTheStatusIsPlainText() async throws {
        let (toolbar, window) = try await makeToolbar()
        defer { window.close() }
        XCTAssertEqual(MacWorkspaceToolbar.searchFieldWidth(detailWidth: 520, isSidebarCollapsed: false), 220)
        XCTAssertEqual(MacWorkspaceToolbar.searchFieldWidth(detailWidth: 280, isSidebarCollapsed: false), 140,
                       "The narrowest detail keeps a field and room for the entry's buttons")
        XCTAssertEqual(MacWorkspaceToolbar.searchFieldWidth(detailWidth: 520, isSidebarCollapsed: false, isEditingNote: true), 210,
                       "Beside a note's format buttons")
        XCTAssertEqual(MacWorkspaceToolbar.searchFieldWidth(detailWidth: 510, isSidebarCollapsed: true), 180,
                       "Beside the status and its buttons")
        XCTAssertEqual(MacWorkspaceToolbar.searchFieldWidth(detailWidth: 280, isSidebarCollapsed: true), 140)
        let splitView = try XCTUnwrap(window.contentView as? NSSplitView)
        splitView.setPosition(200, ofDividerAt: 0)
        splitView.setPosition(500, ofDividerAt: 1)
        await Task { @MainActor in }.value
        XCTAssertEqual(toolbar.searchItem.preferredWidthForSearchField,
                       MacWorkspaceToolbar.searchFieldWidth(detailWidth: splitView.arrangedSubviews[2].frame.width,
                                                            isSidebarCollapsed: false))
        XCTAssertEqual(toolbar.items[MacWorkspaceToolbar.Item.databaseStatus]?.isBordered, false)
    }

    func testTheDetailsButtonsFollowTheEntryAndItsEditor() async throws {
        let presentation = MacWorkspacePresentation()
        let (toolbar, window, _) = try await makeToolbarAndSplitView(presentation: presentation)
        defer { window.close() }
        let session = toolbar.session
        func shown(_ identifiers: [NSToolbarItem.Identifier]) -> [Bool] { identifiers.map { toolbar.items[$0]?.isHidden == false } }
        let entryItems = [MacWorkspaceToolbar.Item.favorite, MacWorkspaceToolbar.Item.edit]
        let editorItems = [MacWorkspaceToolbar.Item.cancelEdit, MacWorkspaceToolbar.Item.saveEdit]
        XCTAssertEqual(shown(entryItems + editorItems), [false, false, false, false], "Nothing is selected")

        session.workspace.selectedEntryID = try XCTUnwrap(session.rootGroup?.allEntries.first).id
        await Task { @MainActor in }.value
        XCTAssertEqual(shown(entryItems + editorItems), [true, true, false, false])

        presentation.beginSelectedEntryEdit(in: session)
        await Task { @MainActor in }.value
        XCTAssertEqual(shown(entryItems + editorItems), [false, false, true, true])
        XCTAssertEqual((toolbar.items[MacWorkspaceToolbar.Item.saveEdit]?.view as? NSControl)?.isEnabled, false, "Nothing changed yet")
        try XCTUnwrap(presentation.entryEditor).form.title = "Changed"
        await Task { @MainActor in }.value
        XCTAssertEqual((toolbar.items[MacWorkspaceToolbar.Item.saveEdit]?.view as? NSControl)?.isEnabled, true)
        presentation.closeEntryEditor()
    }

    func testANotesFormatButtonsShowOnlyInItsEditor() async throws {
        let presentation = MacWorkspacePresentation()
        let (toolbar, window, _) = try await makeToolbarAndSplitView(presentation: presentation)
        defer { window.close() }
        let session = toolbar.session
        let format = [MacWorkspaceToolbar.Item.noteFormat, MacWorkspaceToolbar.Item.noteChecklist, MacWorkspaceToolbar.Item.noteTable,
                      MacWorkspaceToolbar.Item.noteLink, MacWorkspaceToolbar.Item.noteSource]
        presentation.beginNewEntry(in: session)
        await Task { @MainActor in }.value
        XCTAssertTrue(format.allSatisfy { toolbar.items[$0]?.isHidden == true }, "A login has none")
        presentation.closeEntryEditor()

        let note = try XCTUnwrap(session.allEntryTypes.first(where: \.isSecureNote))
        MacWorkspaceCommands(session: session, presentation: presentation).newEntry(ofType: note)
        await Task { @MainActor in }.value
        XCTAssertTrue(format.allSatisfy { toolbar.items[$0]?.isHidden == false })
        presentation.closeEntryEditor()
    }

    func testNewEntryIsOneButtonThatCreatesAnEntry() async throws {
        let (toolbar, window) = try await makeToolbar()
        defer { window.close() }
        let button = try XCTUnwrap(toolbar.items[MacWorkspaceToolbar.Item.add]?.view as? NSButton)
        XCTAssertFalse(button is NSPopUpButton, "No New Group in a pull-down: the File menu and sidebar have it")
        let requests = toolbar.session.workspace.newEntryRequestID
        button.performClick(nil)
        XCTAssertEqual(toolbar.session.workspace.newEntryRequestID, requests + 1)
    }

    private func makeToolbar(readOnly: Bool = false) async throws -> (MacWorkspaceToolbar, NSWindow) {
        let (toolbar, window, _) = try await makeToolbarAndSplitView(readOnly: readOnly)
        return (toolbar, window)
    }

    private func makeToolbarAndSplitView(
        readOnly: Bool = false, presentation: MacWorkspacePresentation = MacWorkspacePresentation()
    ) async throws -> (MacWorkspaceToolbar, NSWindow, NSSplitView) {
        let url = try TestDatabaseSupport.fixtureURL(named: "test", bundle: Bundle(for: Self.self))
        var reference = try TestDatabaseSupport.makeReference(for: url, autoFillEnabled: false)
        reference.isReadOnly = readOnly
        let session = DatabaseViewModel(databaseReference: reference,
            quickUnlockKeyPersistOperation: { _, _, _ in false }, storedKeyPresenceCheck: { _ in false })
        await session.unlock(password: "testpassword123")
        XCTAssertEqual(session.state, .unlocked)
        addTeardownBlock { @MainActor in session.lockRequest(force: true) }
        // Three panes and no autosave name, so nothing is written to the host app's defaults.
        let splitView = NSSplitView()
        splitView.isVertical = true
        for _ in 0..<3 { splitView.addArrangedSubview(NSView()) }
        let toolbar = MacWorkspaceToolbar(session: session, presentation: presentation, splitView: splitView, sortButton: NSPopUpButton())
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = splitView
        window.toolbar = toolbar.toolbar
        return (toolbar, window, splitView)
    }

    private func localized(_ key: String) -> String { String(localized: String.LocalizationValue(key)) }
}
#endif
