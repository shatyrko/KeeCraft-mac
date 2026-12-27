import SwiftUI

/// The library's sections in an icon picker, narrowed by `query`.
struct MacIconLibraryGrid: View {
    let query: String
    let columns: [GridItem]
    var selected: IconLibrary.Icon?
    let choose: (IconLibrary.Icon) -> Void

    var body: some View {
        ForEach(IconLibrary.Kind.allCases) { kind in
            let icons = IconLibrary.shared.icons(kind, matching: query)
            if icons.isEmpty == false {
                Text(kind.title).font(.headline)
                LazyVGrid(columns: columns) {
                    ForEach(icons) { icon in
                        MacIconPickerCell(isSelected: selected == icon) { choose(icon) } content: {
                            if let image = IconLibrary.shared.image(for: icon) {
                                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().frame(width: 28, height: 28)
                            }
                        }
                        .help(icon.name)
                        .accessibilityLabel(Text(verbatim: icon.name))
                        .accessibilityIdentifier("icon-library.\(icon.id)")
                    }
                }
            }
        }
    }
}

struct MacIconPickerCell<Content: View>: View {
    let isSelected: Bool
    let choose: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: choose) {
            content.frame(width: 40, height: 40)
                .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(isSelected ? Color.accentColor : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
