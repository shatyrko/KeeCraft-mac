import AppKit
import SwiftUI

struct MacIconPickerView: View {
    @Bindable var model: MacIconPickerModel
    var database: DatabaseViewModel?
    var download: (() -> Void)?
    var chooseImage: (() -> Void)?
    var importImage: ((URL) -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                TextField("Search Icons", text: $model.query, prompt: Text("Search Icons"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .accessibilityIdentifier("entry-icon-picker.search")
                if model.isDownloading { ProgressView().controlSize(.small) }
            }
            if let error = model.errorMessage { Text(error).foregroundStyle(.red) }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 10) {
                        Button("Choose Image…") { chooseImage?() }
                            .disabled(model.isDownloading)
                            .accessibilityIdentifier("entry-icon-picker.choose-image")
                        Text("Or drop an image file here.").font(.caption).foregroundStyle(.secondary)
                    }
                    if model.purpose == .entry {
                        HStack(spacing: 10) {
                            Button("Download Website Icon") { download?() }
                                .disabled(model.websiteHost == nil || model.isDownloading)
                                .accessibilityIdentifier("entry-icon-picker.download-favicon")
                            if let host = model.shownWebsiteHost {
                                Text("From \(host), through DuckDuckGo").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if database != nil {
                                Button("Manage Custom Icons…") { isManaging = true }
                                    .accessibilityIdentifier("entry-icon-picker.manage")
                            }
                        }
                    }
                    if !model.shownCustomIcons.isEmpty {
                        Text("Custom Icons").font(.headline)
                        LazyVGrid(columns: columns) {
                            ForEach(model.shownCustomIcons) { icon in
                                if let image = NSImage(data: icon.data) {
                                    cell(.custom(uuid: icon.id)) {
                                        Image(nsImage: image).resizable().scaledToFit().frame(width: 28, height: 28)
                                    }.accessibilityIdentifier("entry-icon-picker.custom.\(icon.id.uuidString)")
                                        .accessibilityLabel(icon.name.isEmpty ? String(localized: "Custom icon") : icon.name)
                                }
                            }
                        }
                    }
                    if model.showsStandardIcons {
                        Text("Standard Icons").font(.headline)
                        LazyVGrid(columns: columns) {
                            ForEach(model.standardIconIDs, id: \.self) { id in
                                cell(.standard(iconID: id)) { StandardIconView(iconID: id).font(.title2) }
                                    .accessibilityIdentifier("entry-icon-picker.standard.\(id)")
                            }
                        }
                    }
                    MacIconLibraryGrid(query: model.query, columns: columns, selected: model.libraryIcon) { model.libraryIcon = $0 }
                    if model.findsNothing { Text("No icons found.").foregroundStyle(.secondary) }
                }.padding(4)
            }
        }
        .disabled(model.isDownloading)
        // Files only: a dragged web address is never fetched.
        .dropDestination(for: URL.self) { urls, _ in
            guard model.isDownloading == false, urls.count == 1, let url = urls.first, url.isFileURL, let importImage else { return false }
            importImage(url)
            return true
        }
        .sheet(isPresented: $isManaging, onDismiss: {
            if let database {
                model.refreshCustomIcons(database.customIcons.filter { NSImage(data: $0.data) != nil })
            }
        }) {
            if let database { NavigationStack { CustomIconsView(viewModel: database) } }
        }
    }
    @State private var isManaging = false
    private let columns = [GridItem(.adaptive(minimum: 40), spacing: 12)]
    private func cell<Content: View>(_ selection: EntryIconSelection, @ViewBuilder content: () -> Content) -> some View {
        MacIconPickerCell(isSelected: model.libraryIcon == nil && model.selection == selection, choose: { model.selection = selection }, content: content)
    }
}
