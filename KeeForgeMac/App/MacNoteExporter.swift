import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum MacNoteExportFormat: String, CaseIterable {
    case markdown, pdf

    var commandTitle: String {
        switch self {
        case .markdown: String(localized: "Export as Markdown…")
        case .pdf: String(localized: "Export as PDF…")
        }
    }

    var contentType: UTType {
        switch self {
        case .markdown: UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
        case .pdf: .pdf
        }
    }

    var fileExtension: String { self == .markdown ? "md" : "pdf" }
}

/// What the save panel offers for a note's file. Kept for the next export, but never the password.
struct MacNoteExportOptions: Codable, Equatable {
    enum Paper: String, Codable, CaseIterable {
        case a4, letter

        var title: String { self == .a4 ? "A4" : String(localized: "US Letter") }
        var size: NSSize { self == .a4 ? NSSize(width: 595, height: 842) : NSSize(width: 612, height: 792) }
    }

    enum TextSize: String, Codable, CaseIterable {
        case small, regular, large

        var title: String {
            switch self {
            case .small: String(localized: "Small")
            case .regular: String(localized: "Medium")
            case .large: String(localized: "Large")
            }
        }

        var scale: CGFloat {
            switch self {
            case .small: 0.68
            case .regular: 0.8
            case .large: 1
            }
        }
    }

    var includesTitle = true
    var includesDate = false
    var paper: Paper = ["US", "CA", "MX"].contains(Locale.current.region?.identifier) ? .letter : .a4
    var textSize = TextSize.regular
    var showsPageNumbers = true

    private static let key = "KeeForge.noteExportOptions"

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    func save(in defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

/// Exports one secure note as a Markdown or PDF file. A protected note asks for authentication first.
@MainActor @Observable
final class MacNoteExporter {
    @MainActor @Observable
    final class Form {
        var options = MacNoteExportOptions.saved()
        var password = ""
    }

    private(set) var isExporting = false
    @ObservationIgnored let panels: MacFilePanels
    @ObservationIgnored private weak var session: DatabaseViewModel?
    @ObservationIgnored private let write: @Sendable (Data, URL) throws -> Void
    @ObservationIgnored private let observation = MacObservation()

    init(session: DatabaseViewModel, panels: MacFilePanels = MacFilePanels(),
         write: @escaping @Sendable (Data, URL) throws -> Void = PlainFileWriter.write) {
        self.session = session
        self.panels = panels
        self.write = write
    }

    @discardableResult
    func export(_ entry: KPEntry, as format: MacNoteExportFormat, from window: NSWindow?) -> Task<Void, Never>? {
        guard isExporting == false, let session, session.state == .unlocked else { return nil }
        isExporting = true
        let cycle = session.lockCycleID
        let isCurrent: @MainActor () -> Bool = { [weak session] in session?.state == .unlocked && session?.lockCycleID == cycle }
        // A lock takes the save panel down with it.
        observation.start(reading: { isCurrent() }, onChange: { [weak self] in if $0 == false { self?.panels.cancel() } })
        panels.window = window
        return Task { [self] in
            defer {
                observation.cancel()
                isExporting = false
            }
            guard let markdown = await text(of: entry, in: session), isCurrent() else { return }
            let title = entry.title
            let form = Form()
            guard let url = await panels.saveNote(suggestedName: Self.fileName(title, format), as: format, form: form), isCurrent() else { return }
            form.options.save()
            do {
                let date = entry.lastModificationTime?.formatted(date: .long, time: .shortened)
                guard let data = Self.data(markdown, title: title, date: date, as: format, form.options, password: form.password) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                let write = write
                try await Task.detached(priority: .userInitiated) { try write(data, url) }.value
            } catch {
                guard isCurrent() else { return }
                let alert = NSAlert()
                alert.messageText = String(localized: "Couldn’t Export Note")
                alert.informativeText = error.localizedDescription
                _ = if let window { await alert.beginSheetModal(for: MacWorkspaceAlerts.topmostSheet(of: window)) } else { alert.runModal() }
            }
        }
    }

    /// The note as its page shows it, field references filled in.
    private func text(of entry: KPEntry, in session: DatabaseViewModel) async -> String? {
        if entry.isProtected(.notes) == false, case .resolved(let text) = session.fieldReferenceResolution(of: entry.notes, in: entry) {
            return text
        }
        if session.secretAccess.requiresAuthentication {
            do { try await session.secretAccess.authenticate(reason: String(localized: "Export protected note")) } catch { return nil }
        }
        return session.resolvingFieldReferencesIncludingProtectedValues(entry.notes, in: entry)
    }

    static func data(_ markdown: String, title: String, date: String?, as format: MacNoteExportFormat,
                     _ options: MacNoteExportOptions, password: String = "") -> Data? {
        let title = options.includesTitle && title.isEmpty == false ? title : nil
        let date = options.includesDate ? date : nil
        switch format {
        case .markdown:
            var parts: [String] = []
            if let title, MarkdownNote(markdown: markdown).startsWithTitle(title) == false {
                parts.append(MarkdownNote(blocks: [.init(kind: .heading(1), runs: [.init(text: title)])]).markdown)
            }
            if let date { parts.append(MarkdownNote(blocks: [.init(runs: [.init(text: date, style: .italic)])]).markdown) }
            parts.append(markdown)
            let text = parts.joined(separator: "\n\n")
            return Data((text.hasSuffix("\n") ? text : text + "\n").utf8)
        case .pdf:
            return MacNotePDF.data(.init(markdown: markdown, title: title, date: date),
                                   .init(paper: options.paper.size, scale: options.textSize.scale,
                                         showsPageNumbers: options.showsPageNumbers, password: password))
        }
    }

    static func fileName(_ title: String, _ format: MacNoteExportFormat) -> String {
        var name = title.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.newlines).union(.controlCharacters))
            .joined(separator: "-").trimmingCharacters(in: .whitespaces)
        // A leading dot would hide the file.
        while name.hasPrefix(".") { name.removeFirst() }
        return "\(name.isEmpty ? String(localized: "Note") : String(name.prefix(100))).\(format.fileExtension)"
    }
}

/// The options under the save panel.
struct MacNoteExportForm: View {
    @Bindable var form: MacNoteExporter.Form
    let format: MacNoteExportFormat

    var body: some View {
        Form {
            LabeledContent("Include:") {
                HStack(spacing: 16) {
                    Toggle("Title", isOn: $form.options.includesTitle)
                    Toggle("Date", isOn: $form.options.includesDate)
                    if format == .pdf { Toggle("Page Numbers", isOn: $form.options.showsPageNumbers) }
                }
            }
            if format == .pdf {
                Picker("Paper:", selection: $form.options.paper) {
                    ForEach(MacNoteExportOptions.Paper.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Picker("Text Size:", selection: $form.options.textSize) {
                    ForEach(MacNoteExportOptions.TextSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .fixedSize()
                SecureField("Password:", text: $form.password, prompt: Text("Optional"))
                    .frame(width: 280)
                    .accessibilityIdentifier("note-export.password")
            }
            Text(form.password.isEmpty ? "The file is not encrypted: anyone who can open it can read the note."
                 : "The file asks for this password when it is opened.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.columns)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(width: 440)
    }
}

/// Refuses a password a PDF cannot have, before the panel closes.
@MainActor
final class MacNoteExportValidator: NSObject, NSOpenSavePanelDelegate {
    private let form: MacNoteExporter.Form
    init(form: MacNoteExporter.Form) { self.form = form }

    func panel(_ sender: Any, validate url: URL) throws {
        guard MacNotePDF.isUsablePassword(form.password) else {
            throw CocoaError(.formatting, userInfo: [
                NSLocalizedDescriptionKey: String(localized: "A PDF password can have up to 32 characters: English letters, digits and symbols."),
            ])
        }
    }
}
