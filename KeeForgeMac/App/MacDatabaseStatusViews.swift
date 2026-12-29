import AppKit

/// The status surfaces' warning colour: the boards' amber (#a05a00) in light
/// mode; the system orange reads better on dark.
enum MacStatusPalette {
    static let warning = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange : NSColor(srgbRed: 0xa0 / 255, green: 0x5a / 255, blue: 0, alpha: 1)
    }
}

/// The status line's dot and text: the storage in secondary text, then the
/// state, emphasized when it is a warning.
final class MacStatusLineView: NSStackView {
    let dotView = NSView()
    let textField = NSTextField(labelWithString: "")
    private(set) var line: MacDatabaseStatus.Line?

    init() {
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 4
        detachesHiddenViews = true
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        dotView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 6),
            dotView.heightAnchor.constraint(equalToConstant: 6),
        ])
        textField.font = .systemFont(ofSize: 11)
        textField.textColor = .secondaryLabelColor
        textField.lineBreakMode = .byTruncatingTail
        textField.maximumNumberOfLines = 1
        textField.cell?.truncatesLastVisibleLine = true
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addArrangedSubview(dotView)
        addArrangedSubview(textField)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    static func color(for dot: MacDatabaseStatus.Dot) -> NSColor {
        switch dot {
        case .synced: .systemGreen
        case .neutral: .systemGray
        case .warning: .systemOrange
        }
    }

    func update(_ line: MacDatabaseStatus.Line, short: Bool = false) {
        self.line = line
        dotView.isHidden = line.dot == nil
        dotView.layer?.backgroundColor = line.dot.map { Self.color(for: $0).cgColor }
        let font = NSFont.systemFont(ofSize: 11)
        let text = NSMutableAttributedString()
        if short == false || line.state == nil, let storage = line.storage {
            text.append(NSAttributedString(string: storage, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            if line.state != nil {
                text.append(NSAttributedString(string: MacDatabaseStatus.separator,
                                               attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            }
        }
        if let state = line.state {
            let isWarning = line.dot == .warning
            text.append(NSAttributedString(string: state, attributes: [
                .font: isWarning ? NSFont.systemFont(ofSize: 11, weight: .semibold) : font,
                .foregroundColor: isWarning ? MacStatusPalette.warning : NSColor.secondaryLabelColor,
            ]))
        }
        textField.attributedStringValue = text
        textField.toolTip = text.string
        setAccessibilityLabel(text.string)
    }
}

/// The database's initial on a colour of its own, which stays the same from one time to the next.
final class MacDatabaseTileView: NSView {
    static let side: CGFloat = 30
    private static let colours: [NSColor] = [.systemBlue, .systemIndigo, .systemPurple, .systemPink, .systemOrange, .systemTeal, .systemGreen]
    private let gradient = CAGradientLayer()
    private let letter = NSTextField(labelWithString: "")
    private var colour = NSColor.systemBlue

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        gradient.cornerRadius = 8
        gradient.cornerCurve = .continuous
        layer?.addSublayer(gradient)
        letter.font = NSFont.systemFont(ofSize: 15, weight: .bold).rounded
        letter.textColor = .white
        letter.setAccessibilityElement(false)
        letter.translatesAutoresizingMaskIntoConstraints = false
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(letter)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.side),
            heightAnchor.constraint(equalToConstant: Self.side),
            letter.centerXAnchor.constraint(equalTo: centerXAnchor),
            letter.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var wantsUpdateLayer: Bool { true }

    func update(name: String) {
        letter.stringValue = String(name.prefix(1)).localizedUppercase
        // Not `hashValue`, which is another one after every launch.
        colour = Self.colours[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 9973 } % Self.colours.count]
        needsDisplay = true
    }

    override func updateLayer() {
        let top = colour.blended(withFraction: 0.25, of: .white) ?? colour
        let bottom = colour.blended(withFraction: 0.15, of: .black) ?? colour
        // The layer's origin is at the bottom.
        gradient.colors = [bottom.cgColor, top.cgColor]
    }

    override func layout() {
        super.layout()
        gradient.frame = bounds
    }
}

private extension NSFont {
    var rounded: NSFont { fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: pointSize) } ?? self }
}

/// The database's tile and name with a chevron, which opens the menu of databases.
final class MacDatabaseNameButton: NSView {
    /// What it needs beside the name.
    static let otherRoom: CGFloat = 16 + MacDatabaseTileView.side + 9
    let tile = MacDatabaseTileView()
    let nameField = NSTextField(labelWithString: "")
    var onPress: (() -> Void)?
    private let chevron = NSImageView()
    private var isHovering = false { didSet { updateHighlight() } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        nameField.font = .systemFont(ofSize: 15, weight: .semibold)
        nameField.lineBreakMode = .byTruncatingTail
        nameField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameField.setAccessibilityIdentifier("sidebar.status-card.name")
        chevron.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        chevron.contentTintColor = .secondaryLabelColor
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [tile, nameField, chevron] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            nameField.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 9),
            nameField.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.leadingAnchor.constraint(equalTo: nameField.trailingAnchor, constant: 4),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.popUpButton)
        setAccessibilityIdentifier("sidebar.status-card.databases")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func updateHighlight() {
        chevron.contentTintColor = isHovering ? .labelColor : .secondaryLabelColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
    override func mouseDown(with event: NSEvent) { onPress?() }
    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return true
    }
}

/// The database's card at the top of the sidebar: its name, which opens the menu of the
/// other databases, Database Settings, Sync Now (cloud only) and Lock, the status line, and the one
/// recovery action the state offers. Always shown while the database is open.
final class MacSidebarStatusCardView: NSView {
    static let identifier = "sidebar.status-card"

    enum Control {
        case settings
        case syncNow
        case lock
        case action
        case readOnly
        case databases
    }

    /// The board's fills, which the system has no equivalent for: white over
    /// the light sidebar, a faint white over the dark one.
    static let fillColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.08) : NSColor.white.withAlphaComponent(0.85)
    }
    static let borderColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.1) : NSColor.black.withAlphaComponent(0.08)
    }

    var onControl: ((Control) -> Void)?
    private(set) var status: MacDatabaseStatus?
    let nameButton = MacDatabaseNameButton()
    var nameField: NSTextField { nameButton.nameField }
    let readOnlyBadge = NSButton(title: "", target: nil, action: nil)
    let settingsButton = MacSidebarStatusCardView.iconButton(
        symbol: "gearshape", label: String(localized: "Database Settings"), identifier: "database-details.button")
    let syncButton = MacSidebarStatusCardView.iconButton(
        symbol: "arrow.triangle.2.circlepath", label: String(localized: "Sync Now"), identifier: "database.cloud-sync-now")
    let lockButton = MacLockButton()
    let lineView = MacStatusLineView()
    let actionButton = NSButton(title: "", target: nil, action: nil)
    let box = NSBox()
    /// Below this width (the sidebar's minimum is 200, its ideal 240) the line
    /// drops the storage name so the card keeps the name whole (DarkMin).
    static let compactWidth: CGFloat = 230
    /// The narrowest the name gets beside the read-only pill; below it the pill takes its own line.
    static let minimumNameWidth: CGFloat = 64
    private(set) var isCompact = false
    /// The pill sits after the name while both fit, on its own line otherwise.
    private(set) var readOnlyBadgeHasOwnLine = false
    private let header: NSStackView
    private let stack: NSStackView
    private lazy var nameMinimumWidth = nameField.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)

    init() {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header = NSStackView(views: [nameButton, readOnlyBadge, spacer, settingsButton, syncButton, lockButton])
        stack = NSStackView(views: [header, lineView, actionButton])
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityIdentifier(Self.identifier)

        box.boxType = .custom
        box.borderWidth = 0.5
        box.borderColor = Self.borderColor
        box.cornerRadius = 16
        box.fillColor = Self.fillColor
        box.contentViewMargins = .zero
        box.translatesAutoresizingMaskIntoConstraints = false

        nameButton.onPress = { [weak self] in self?.onControl?(.databases) }
        nameMinimumWidth.priority = .defaultHigh
        nameMinimumWidth.isActive = true

        readOnlyBadge.isBordered = false
        readOnlyBadge.wantsLayer = true
        readOnlyBadge.layer?.cornerRadius = 7
        readOnlyBadge.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        readOnlyBadge.contentTintColor = .controlAccentColor
        readOnlyBadge.imagePosition = .noImage
        readOnlyBadge.attributedTitle = NSAttributedString(
            string: String(localized: "Read-only").uppercased(),
            attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .bold), .foregroundColor: NSColor.controlAccentColor]
        )
        readOnlyBadge.setAccessibilityLabel(String(localized: "Read-only database"))
        readOnlyBadge.toolTip = String(localized: "Read-only database")
        readOnlyBadge.setAccessibilityIdentifier("sidebar.status-card.read-only")
        readOnlyBadge.setContentHuggingPriority(.required, for: .horizontal)
        readOnlyBadge.setContentCompressionResistancePriority(.required, for: .horizontal)

        lineView.textField.setAccessibilityIdentifier("sidebar.status-card.line")
        actionButton.bezelStyle = .push
        actionButton.controlSize = .small
        actionButton.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))

        for (button, control) in [(settingsButton, Control.settings), (syncButton, .syncNow), (lockButton, .lock),
                                  (actionButton, .action), (readOnlyBadge, .readOnly)] {
            button.target = self
            button.action = #selector(controlClicked(_:))
            button.tag = control.tag
        }

        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 2
        header.setCustomSpacing(4, after: nameButton)
        header.setCustomSpacing(6, after: settingsButton)
        header.setCustomSpacing(6, after: syncButton)
        header.detachesHiddenViews = true

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.setCustomSpacing(8, after: lineView)
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: 7, left: 8, bottom: 7, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
        lineView.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -20).isActive = true

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        box.contentView = content
        addSubview(box)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            box.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            box.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            box.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ status: MacDatabaseStatus) {
        guard status != self.status else { return }
        self.status = status
        nameField.stringValue = status.name
        nameButton.tile.update(name: status.name)
        nameButton.toolTip = String(localized: "Switch Database")
        nameButton.setAccessibilityLabel(status.name)
        nameMinimumWidth.constant = min(nameField.intrinsicContentSize.width, Self.minimumNameWidth).rounded(.up)
        readOnlyBadge.isHidden = status.isReadOnly == false
        settingsButton.isEnabled = status.canShowSettings
        syncButton.isHidden = status.offersSyncNow == false
        syncButton.isEnabled = status.canSyncNow
        lockButton.isEnabled = status.canLock
        lineView.isHidden = status.showsLine == false
        lineView.update(status.line, short: isCompact || status.offersSyncNow == false)
        actionButton.isHidden = status.action == nil
        actionButton.title = status.action?.title ?? ""
        actionButton.isEnabled = status.isActionEnabled
        actionButton.setAccessibilityIdentifier(status.action?.accessibilityIdentifier)
        setAccessibilityLabel(status.name)
    }

    override func layout() {
        super.layout()
        placeReadOnlyBadge()
        let compact = bounds.width < Self.compactWidth
        guard compact != isCompact else { return }
        isCompact = compact
        if let status { lineView.update(status.line, short: compact || status.offersSyncNow == false) }
    }

    /// Measured against the header's width: the name keeps `minimumNameWidth` (or its whole width if shorter).
    private func placeReadOnlyBadge() {
        guard header.frame.width > 0 else { return }
        let buttons = [settingsButton, syncButton, lockButton].filter { $0.isHidden == false }
        let trailing = buttons.reduce(header.spacing) { $0 + 6 + $1.fittingSize.width }
        let needed = nameMinimumWidth.constant + MacDatabaseNameButton.otherRoom + header.customSpacing(after: nameButton)
            + readOnlyBadge.intrinsicContentSize.width + trailing
        let ownLine = readOnlyBadge.isHidden == false && header.frame.width < needed
        guard ownLine != readOnlyBadgeHasOwnLine else { return }
        readOnlyBadgeHasOwnLine = ownLine
        readOnlyBadge.removeFromSuperview()
        if ownLine {
            stack.insertArrangedSubview(readOnlyBadge, at: 1)
        } else {
            header.insertArrangedSubview(readOnlyBadge, at: 1)
        }
        needsLayout = true
    }

    @objc private func controlClicked(_ sender: NSButton) {
        guard let control = Control(tag: sender.tag) else { return }
        onControl?(control)
    }

    static func iconButton(symbol: String, label: String, identifier: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: nil, action: nil)
        button.isBordered = false
        button.bezelStyle = .accessoryBarAction
        button.showsBorderOnlyWhileMouseInside = true
        button.contentTintColor = .secondaryLabelColor
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 28),
            button.heightAnchor.constraint(equalToConstant: 28),
        ])
        return button
    }
}

/// The lock at the end of the bar: a red padlock on a pale red circle, as the padlock on the doors.
final class MacLockButton: NSButton {
    private static let side: CGFloat = 32
    private var isHovering = false { didSet { needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        let label = String(localized: "Lock Database")
        image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: label)
        symbolConfiguration = .init(pointSize: 16, weight: .semibold)
        contentTintColor = .systemRed
        isBordered = false
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = Self.side / 2
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilityIdentifier("lock.button")
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.side),
            heightAnchor.constraint(equalToConstant: Self.side),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(isHovering && isEnabled ? 0.26 : 0.14).cgColor
    }

    /// The circle is the whole button.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override var wantsUpdateLayer: Bool { true }
    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }
}

private extension MacSidebarStatusCardView.Control {
    static let all: [Self] = [.settings, .syncNow, .lock, .action, .readOnly, .databases]

    var tag: Int { Self.all.firstIndex(of: self) ?? 0 }

    init?(tag: Int) {
        guard Self.all.indices.contains(tag) else { return nil }
        self = Self.all[tag]
    }
}

/// The notices above the entry list (SyncProblems board): sync and upload
/// problems and transient sync results, each with the action it offers.
final class MacWorkspaceNoticesView: NSStackView {
    var onAction: ((MacDatabaseStatus.Notice.Action) -> Void)?
    private(set) var notices: [MacDatabaseStatus.Notice] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        edgeInsets = NSEdgeInsetsZero
        detachesHiddenViews = true
        isHidden = true
        setAccessibilityIdentifier("entry-list.notices")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// One card per notice, in order.
    var noticeViews: [MacWorkspaceNoticeView] {
        arrangedSubviews.compactMap { $0 as? MacWorkspaceNoticeView }
    }

    func update(_ notices: [MacDatabaseStatus.Notice]) {
        guard notices != self.notices else { return }
        self.notices = notices
        for view in arrangedSubviews { view.removeFromSuperview() }
        for notice in notices {
            let view = MacWorkspaceNoticeView(notice: notice)
            view.onAction = { [weak self] in self?.onAction?($0) }
            addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: widthAnchor, constant: -24).isActive = true
        }
        isHidden = notices.isEmpty
        edgeInsets = notices.isEmpty ? NSEdgeInsetsZero : NSEdgeInsets(top: 8, left: 12, bottom: 0, right: 12)
    }
}

final class MacWorkspaceNoticeView: NSView {
    /// Lines the button up with the text after the icon.
    static let actionIndent: CGFloat = 21
    let notice: MacDatabaseStatus.Notice
    let textField: NSTextField
    let actionButton = NSButton(title: "", target: nil, action: nil)
    var onAction: ((MacDatabaseStatus.Notice.Action) -> Void)?

    init(notice: MacDatabaseStatus.Notice) {
        self.notice = notice
        textField = NSTextField(wrappingLabelWithString: notice.text)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(notice.text)
        setAccessibilityIdentifier(notice.accessibilityIdentifier)

        let box = NSBox()
        box.boxType = .custom
        box.borderWidth = 0.5
        box.borderColor = .separatorColor
        box.cornerRadius = 10
        box.fillColor = .controlBackgroundColor
        box.contentViewMargins = .zero
        box.translatesAutoresizingMaskIntoConstraints = false

        let symbol = notice.isWarning ? "exclamationmark.triangle.fill" : "icloud.slash"
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = notice.isWarning ? MacStatusPalette.warning : .secondaryLabelColor
        icon.setContentHuggingPriority(.required, for: .horizontal)
        textField.font = .systemFont(ofSize: 12, weight: .semibold)
        textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let titleRow = NSStackView(views: [icon, textField])
        titleRow.orientation = .horizontal
        titleRow.alignment = .firstBaseline
        titleRow.spacing = 7

        // The board's accent-filled primary button, without taking Return from the window.
        actionButton.bezelStyle = .push
        actionButton.bezelColor = .controlAccentColor
        actionButton.attributedTitle = NSAttributedString(string: notice.action?.title ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold),
            .foregroundColor: NSColor.alternateSelectedControlTextColor,
        ])
        actionButton.isHidden = notice.action == nil
        actionButton.keyEquivalent = ""
        actionButton.isEnabled = notice.isActionEnabled
        actionButton.setAccessibilityIdentifier(notice.actionAccessibilityIdentifier)
        actionButton.target = self
        actionButton.action = #selector(actionClicked(_:))

        let actionRow = NSStackView(views: [actionButton])
        actionRow.edgeInsets = NSEdgeInsets(top: 0, left: Self.actionIndent, bottom: 0, right: 0)
        actionRow.isHidden = notice.action == nil
        let stack = NSStackView(views: [titleRow, actionRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.detachesHiddenViews = true
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        stack.setCustomSpacing(8, after: titleRow)
        stack.translatesAutoresizingMaskIntoConstraints = false
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        box.contentView = content
        addSubview(box)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.topAnchor.constraint(equalTo: topAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        if textField.preferredMaxLayoutWidth != textField.frame.width {
            textField.preferredMaxLayoutWidth = textField.frame.width
        }
    }

    @objc private func actionClicked(_ sender: NSButton) {
        guard let action = notice.action else { return }
        onAction?(action)
    }
}
