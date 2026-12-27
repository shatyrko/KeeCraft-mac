#if os(macOS)
import AppKit

/// The color icons that ship with the Mac app, for the icon pickers. Nothing is
/// downloaded; a chosen icon is stored in the database as a custom icon.
@MainActor
final class IconLibrary {
    enum Kind: String, CaseIterable, Identifiable {
        case general
        case logos

        var id: Self { self }
        var title: String {
            switch self {
            case .general: String(localized: "General Icons")
            case .logos: String(localized: "Logos")
            }
        }
    }

    struct Icon: Identifiable, Hashable {
        let kind: Kind
        let file: String
        let name: String
        /// What a search looks in: the name and the other words for it, folded.
        fileprivate let searchText: String

        var id: String { "\(kind.rawValue)/\(file)" }
    }

    private struct Index: Decodable {
        struct Item: Decodable {
            let file: String
            let name: String
            let terms: [String]
        }
        let general: [Item]
        let logos: [Item]
    }

    static let shared = IconLibrary(directory: Bundle.main.url(forResource: "IconLibrary", withExtension: nil))

    private let directory: URL?
    private let images = NSCache<NSString, NSImage>()
    /// Read on first use, so only a picker costs anything.
    private lazy var iconsByKind: [Kind: [Icon]] = readIcons()

    init(directory: URL?) {
        self.directory = directory
        images.countLimit = 600
    }

    /// The icons whose name or other words hold every word of `query`, those
    /// whose name starts with it first. All of them for an empty query.
    func icons(_ kind: Kind, matching query: String = "") -> [Icon] {
        let all = iconsByKind[kind] ?? []
        let query = Self.folded(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let words = query.split(separator: " ")
        guard words.isEmpty == false else { return all }
        let matches = all.filter { icon in words.allSatisfy { icon.searchText.contains($0) } }
        return matches.filter { $0.searchText.hasPrefix(query) } + matches.filter { $0.searchText.hasPrefix(query) == false }
    }

    func data(for icon: Icon) throws -> Data {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        return try Data(contentsOf: directory.appendingPathComponent("\(icon.id).webp"))
    }

    func image(for icon: Icon) -> NSImage? {
        if let image = images.object(forKey: icon.id as NSString) { return image }
        guard let data = try? data(for: icon), let image = NSImage(data: data) else { return nil }
        images.setObject(image, forKey: icon.id as NSString)
        return image
    }

    private func readIcons() -> [Kind: [Icon]] {
        guard let url = directory?.appendingPathComponent("index.json"), let data = try? Data(contentsOf: url),
              let index = try? JSONDecoder().decode(Index.self, from: data) else { return [:] }
        func icons(_ items: [Index.Item], _ kind: Kind) -> [Icon] {
            items.map { Icon(kind: kind, file: $0.file, name: $0.name,
                             searchText: Self.folded(([$0.name] + $0.terms).joined(separator: " "))) }
        }
        return [.general: icons(index.general, .general), .logos: icons(index.logos, .logos)]
    }

    private static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
#endif
