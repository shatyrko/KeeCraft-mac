import AppKit

/// Follows where the user is in a workspace window, for its search field: in the note, or in
/// the list and the sidebar.
@MainActor
final class MacSearchScope {
    private let session: DatabaseViewModel
    private let finder: MacNoteFinder
    private weak var detail: NSView?
    private let entryViews: [NSView]
    /// Whether the detail shows a secure note or its editor.
    var showsNote: () -> Bool = { false }
    private var clickMonitor: Any?
    private var responderObservation: NSKeyValueObservation?
    private var textObserver: NSObjectProtocol?

    init(session: DatabaseViewModel, finder: MacNoteFinder, detail: NSView, entryViews: [NSView]) {
        self.session = session
        self.finder = finder
        self.detail = detail
        self.entryViews = entryViews
        finder.textView = { [weak self] in self?.noteTextView }
    }

    isolated deinit { stop() }

    func start(in window: NSWindow) {
        stop()
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self, weak window] event in
            MainActor.assumeIsolated {
                if let window, event.window === window { self?.clicked(at: event.locationInWindow, in: window) }
            }
            return event
        }
        responderObservation = window.observe(\.firstResponder) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.focused(window.firstResponder) }
        }
        textObserver = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: nil, queue: nil
        ) { [weak self] notification in
            guard Thread.isMainThread, let storage = notification.object as? NSTextStorage else { return }
            let edited = ObjectIdentifier(storage)
            MainActor.assumeIsolated {
                guard let self, let shown = self.finder.textView()?.textStorage, ObjectIdentifier(shown) == edited else { return }
                self.finder.refresh()
            }
        }
    }

    func stop() {
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        responderObservation = nil
        textObserver.map(NotificationCenter.default.removeObserver)
        textObserver = nil
    }

    func clicked(at point: NSPoint, in window: NSWindow) {
        // The toolbar lies over the columns.
        guard point.y < window.contentLayoutRect.maxY else { return }
        if let detail, detail.bounds.contains(detail.convert(point, from: nil)) {
            enterNote()
        } else if entryViews.contains(where: { $0.bounds.contains($0.convert(point, from: nil)) }) {
            finder.leave()
        }
    }

    private func focused(_ responder: NSResponder?) {
        guard let view = responder as? NSView else { return }
        if view is MacNoteTextView || view is MacNoteSourceTextView {
            enterNote()
        } else if entryViews.contains(where: { view.isDescendant(of: $0) }), (view as? NSTextView)?.isFieldEditor != true {
            finder.leave()
        }
    }

    func enterNote() {
        if showsNote() { finder.enter(carrying: session.searchText) }
    }

    /// The note's text view, or the tallest one: the editor's plain Markdown is SwiftUI's own.
    private var noteTextView: NSTextView? {
        guard showsNote(), let detail else { return nil }
        var found: [NSTextView] = []
        func collect(_ view: NSView) {
            if let text = view as? NSTextView, text.isFieldEditor == false, text.isHiddenOrHasHiddenAncestor == false { found.append(text) }
            view.subviews.forEach(collect)
        }
        collect(detail)
        return found.first { $0 is MacNoteTextView || $0 is MacNoteSourceTextView } ?? found.max { $0.frame.height < $1.frame.height }
    }
}
