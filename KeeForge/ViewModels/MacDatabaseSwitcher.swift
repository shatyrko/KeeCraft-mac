#if os(macOS)
import AppKit

/// The menu under the database's name: every database that can be opened here, the ones open
/// now with an open padlock, a lock for each of those, and the way to the Databases window.
@MainActor
struct MacDatabaseSwitcher {
    struct Database: Equatable {
        let id: UUID
        var name: String
        var isUnlocked = false
    }

    var databases: @MainActor () -> [Database] = { [] }
    /// Shows a database in the place of the window it was chosen in.
    var show: @MainActor (UUID, NSWindow?) -> Void = { _, _ in }
    var lock: @MainActor (UUID) -> Void = { _ in }
    var showAll: @MainActor () -> Void = {}

    func menu(current session: DatabaseViewModel, in window: NSWindow?) -> NSMenu {
        let currentID = session.databaseReference.id
        var databases = databases()
        if databases.contains(where: { $0.id == currentID }) == false {
            databases.append(Database(id: currentID, name: session.databaseDisplayName, isUnlocked: session.state == .unlocked))
        }
        // The order stays the same from one time to the next.
        databases.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let menu = NSMenu()
        for database in databases {
            let item = MacActionMenuItem(title: database.name) { [weak window] in
                if database.id != currentID { show(database.id, window) }
            }
            item.state = database.id == currentID ? .on : .off
            item.image = Self.padlock(isOpen: database.isUnlocked)
            menu.addItem(item)
        }
        let unlocked = databases.filter(\.isUnlocked)
        if unlocked.count > 1 {
            menu.addItem(.separator())
            for database in unlocked {
                menu.addItem(MacActionMenuItem(title: String(localized: "Lock “\(database.name)”")) { lock(database.id) })
            }
        }
        menu.addItem(.separator())
        menu.addItem(MacActionMenuItem(title: String(localized: "All Databases…")) { showAll() })
        return menu
    }

    private static func padlock(isOpen: Bool) -> NSImage? {
        NSImage(systemSymbolName: isOpen ? "lock.open.fill" : "lock.fill",
                accessibilityDescription: isOpen ? String(localized: "Unlocked") : String(localized: "Locked"))?
            .withSymbolConfiguration(.init(paletteColors: [isOpen ? .systemGreen : .secondaryLabelColor]))
    }
}
#endif
