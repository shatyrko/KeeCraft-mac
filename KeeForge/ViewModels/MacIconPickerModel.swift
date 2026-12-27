#if os(macOS)
import Foundation
import Observation

@MainActor @Observable
final class MacIconPickerModel {
    enum Purpose { case entry, group }
    let purpose: Purpose
    /// Nil while a custom icon hides the preselected standard one, which can then be chosen.
    let original: EntryIconSelection?
    var selection: EntryIconSelection { didSet { libraryIcon = nil } }
    /// Chosen instead of `selection`; it has to be stored in the database first.
    var libraryIcon: IconLibrary.Icon?
    var query = ""
    private(set) var customIcons: [DatabaseViewModel.CustomIcon]
    let standardIconIDs = KPEntry.standardIconNames.keys.sorted()
    let websiteHost: String?
    /// The host named beside Download Website Icon; nil for a protected URL, which stays concealed.
    let shownWebsiteHost: String?
    private(set) var isDownloading = false
    var errorMessage: String?
    private var downloadTask: Task<Void, Never>?
    private var ended = false
    var canUse: Bool {
        guard !ended, !isDownloading else { return false }
        if libraryIcon != nil { return true }
        guard selection != original else { return false }
        switch selection {
        case .standard(let id): return standardIconIDs.contains(id)
        case .custom(let id): return customIcons.contains { $0.id == id }
        }
    }

    init(
        purpose: Purpose, selection: EntryIconSelection, customIcons: [DatabaseViewModel.CustomIcon] = [],
        replacesCustomIcon: Bool = false, websiteURL: String = "", isWebsiteURLProtected: Bool = false
    ) {
        self.purpose = purpose
        original = replacesCustomIcon ? nil : selection
        self.selection = selection
        self.customIcons = purpose == .group ? [] : customIcons
        websiteHost = purpose == .entry ? FaviconService.extractDomain(from: websiteURL) : nil
        shownWebsiteHost = isWebsiteURLProtected ? nil : websiteHost
    }

    private var searchedText: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Standard icons have no names to search.
    var showsStandardIcons: Bool { searchedText.isEmpty }
    var shownCustomIcons: [DatabaseViewModel.CustomIcon] {
        searchedText.isEmpty ? customIcons : customIcons.filter { $0.name.localizedStandardContains(searchedText) }
    }
    var findsNothing: Bool {
        showsStandardIcons == false && shownCustomIcons.isEmpty
            && IconLibrary.Kind.allCases.allSatisfy { IconLibrary.shared.icons($0, matching: query).isEmpty }
    }

    func refreshCustomIcons(_ icons: [DatabaseViewModel.CustomIcon]) {
        guard !ended, purpose == .entry else { return }
        customIcons = icons
    }

    func download(_ operation: @escaping @MainActor () async throws -> Void, completion: @escaping @MainActor () -> Void) {
        guard websiteHost != nil else { return }
        perform(operation, completion: completion)
    }

    /// Reads and stores an image of the user's own, busy and failing like a download.
    func importImage(_ operation: @escaping @MainActor () async throws -> Void, completion: @escaping @MainActor () -> Void) {
        perform(operation, completion: completion)
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void, completion: @escaping @MainActor () -> Void) {
        guard !ended, !isDownloading else { return }
        isDownloading = true
        errorMessage = nil
        downloadTask = Task { [weak self] in
            do {
                try await operation()
                guard let self, !ended, !Task.isCancelled else { return }
                isDownloading = false
                completion()
            } catch {
                guard let self, !ended else { return }
                isDownloading = false
                if !(error is CancellationError) { errorMessage = error.localizedDescription }
            }
        }
    }

    func end() {
        ended = true
        customIcons = []
        downloadTask?.cancel()
        downloadTask = nil
        isDownloading = false
        errorMessage = nil
    }
}
#endif
