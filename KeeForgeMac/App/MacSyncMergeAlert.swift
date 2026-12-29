import AppKit

/// Before both devices' changes are merged: what would change in the database on this Mac.
@MainActor
enum MacSyncMergeAlert {
    static func make(name: String, summary: KDBXMerger.Summary) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(localized: "Merge the Changes in “\(name)”?")
        alert.informativeText = String(localized: "It changed on this Mac and on the other device. Merging changes this here:")
            + "\n\n" + lines(summary).joined(separator: "\n")
            + "\n\n" + String(localized: "Then the other device gets the merged database. A backup of the one on this Mac is kept.")
        alert.addButton(withTitle: String(localized: "Merge")).setAccessibilityIdentifier("sync.merge.confirm")
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\u{1b}"
        return alert
    }

    static func lines(_ summary: KDBXMerger.Summary) -> [String] {
        let counts = [
            (String(localized: "Entries to Add:"), summary.entriesAdded),
            (String(localized: "Entries to Update:"), summary.entriesUpdated),
            (String(localized: "Entries to Move:"), summary.entriesMoved),
            (String(localized: "Groups to Add:"), summary.groupsAdded),
            (String(localized: "Groups to Update:"), summary.groupsUpdated + summary.groupsMoved),
            (String(localized: "Earlier Versions to Add:"), summary.historyItemsAdded),
            (String(localized: "Items to Delete:"), summary.deletionsApplied),
            (String(localized: "Icons to Add:"), summary.customIconsSpliced + summary.customIconsUpdated),
            (String(localized: "Deletion Records to Update:"), summary.tombstonesAdded + summary.tombstonesDropped),
        ].filter { $0.1 > 0 }.map { "\($0.0) \($0.1.formatted())" }
        return counts.isEmpty ? [String(localized: "Only settings of the database.")] : counts
    }

    /// On the Settings window, where Sync was pressed; on its own when that was closed meanwhile.
    static func ask(name: String, summary: KDBXMerger.Summary, over window: NSWindow?) async -> Bool {
        let alert = make(name: name, summary: summary)
        if let window, window.isVisible, window.attachedSheet == nil {
            return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
        }
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }
}
