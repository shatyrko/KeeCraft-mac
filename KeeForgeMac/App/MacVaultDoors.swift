import AppKit
import SwiftUI

/// Locking and unlocking, seen: two doors in front of the database, with the unlock page's padlock
/// where that page has it. Unlocking opens it and the doors part; locking brings the doors together
/// over the window as it is, and the database locks the moment they meet. No picture of
/// the window is taken.
@MainActor
final class MacVaultDoors {
    static let duration: CFTimeInterval = 0.62
    /// When the closing doors have met.
    static let meeting: CFTimeInterval = duration * 0.7
    private let session: DatabaseViewModel
    private let presentation: MacWorkspacePresentation
    private weak var window: NSWindow?
    private(set) var curtain: MacVaultCurtainView?
    private var isWatching = false
    private var padlockOffset = CGSize.zero
    private var isLocking = false
    /// An open database read again, as Sync Now does, was never locked.
    private var isReloading = false
    /// How long the unlock page stays while the key is checked; then the steps show.
    static let patience: Duration = .milliseconds(1500)
    /// Nobody sees it, or asked for less motion.
    var isWanted: @MainActor (NSWindow) -> Bool = {
        $0.isVisible && $0.isMiniaturized == false && $0.occlusionState.contains(.visible)
            && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion == false
    }

    init(session: DatabaseViewModel, presentation: MacWorkspacePresentation) {
        self.session = session
        self.presentation = presentation
    }

    func start(in window: NSWindow) {
        self.window = window
        isWatching = true
        presentation.lockBehindDoors = { [weak self] in self?.lock() ?? false }
        watch()
    }

    func stop() {
        isWatching = false
        presentation.lockBehindDoors = nil
        finish()
    }

    // MARK: Locking

    /// Closes the doors and locks. False leaves the lock to the caller: there is a question
    /// to ask first, or nothing to see.
    private func lock() -> Bool {
        if isLocking { return true }
        guard let window, isWanted(window), window.attachedSheet == nil, session.state == .unlocked,
              session.hasUnsavedEditor == false, session.isDirty == false, session.isSaving == false else { return false }
        finish()
        isLocking = true
        let curtain = MacVaultCurtainView(isOpening: false, padlock: padlockCentre(in: window))
        show(curtain, in: window)
        curtain.run { [weak self, weak curtain] in
            if let self, self.curtain === curtain { self.finish() }
        }
        // Not left to the animation, which a covered window may never finish.
        Task { [session, weak self] in
            try? await Task.sleep(for: .seconds(Self.meeting))
            // Locked by something else meanwhile, there is nothing left to do.
            if session.state == .unlocked { DatabaseCommands(session: session).lock() }
            self?.isLocking = false
        }
        return true
    }

    // MARK: Unlocking

    private func watch() {
        guard isWatching else { return }
        withObservationTracking {
            _ = session.state
        } onChange: { [weak self] in
            // Before the change, so the database is never seen without the doors first.
            MainActor.assumeIsolated { self?.stateWillChange() }
            Task { @MainActor [weak self] in
                self?.stateDidChange()
                self?.watch()
            }
        }
    }

    private func stateWillChange() {
        switch session.state {
        case .unlocked: isReloading = true
        case .unlocking: break
        default: holdForm()
        }
        guard session.state == .unlocking, isReloading == false else { return }
        finish()
        guard let window, isWanted(window), window.attachedSheet == nil else { return }
        show(MacVaultCurtainView(isOpening: true, padlock: padlockCentre(in: window)), in: window)
    }

    private func stateDidChange() {
        if session.state != .unlocking {
            isReloading = false
            presentation.holdsUnlockForm = false
        }
        guard let curtain, let window else { return }
        guard curtain.isOpening else {
            // The window's controls moved with the toolbar.
            curtain.spareWindowControls(of: window)
            if session.state != .locked { finish() }
            return
        }
        guard session.state == .unlocked else { return finish() }
        // The database is laid out first, so no frame is lost to that work.
        Task { @MainActor [weak self, weak curtain] in
            try? await Task.sleep(for: .milliseconds(30))
            guard let self, let curtain, self.curtain === curtain else { return }
            window.contentView?.layoutSubtreeIfNeeded()
            curtain.spareWindowControls(of: window)
            curtain.run { [weak self, weak curtain] in
                if let self, self.curtain === curtain { self.finish() }
            }
        }
    }

    /// A server or a YubiKey has something to say meanwhile, so there the steps show at once.
    private func holdForm() {
        guard session.databaseReference.isCloudBacked == false, session.databaseReference.hardwareKey == nil else { return }
        presentation.holdsUnlockForm = true
        let cycle = session.lockCycleID
        Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            guard let self, session.lockCycleID == cycle, session.state == .unlocking else { return }
            presentation.holdsUnlockForm = false
        }
    }

    /// Where the unlock page has its padlock. That page is centred, so its distance from the middle
    /// also fits a window that was resized since.
    private func padlockCentre(in window: NSWindow) -> CGPoint {
        guard let content = window.contentView, let frameView = content.superview else { return .zero }
        let middle = CGPoint(x: content.frame.midX, y: content.frame.midY)
        if let frame = presentation.padlockFrame {
            let point = CGPoint(x: content.frame.minX + frame.midX, y: content.frame.maxY - frame.midY)
            padlockOffset = CGSize(width: point.x - middle.x, height: point.y - middle.y)
            // The next one is reported when the page shows again.
            presentation.padlockFrame = nil
        }
        let inset = MacPadlock.side / 2 + 20
        return CGPoint(x: middle.x + padlockOffset.width,
                       y: min(max(middle.y + padlockOffset.height, inset), max(frameView.bounds.height - inset, inset)))
    }

    private func show(_ curtain: MacVaultCurtainView, in window: NSWindow) {
        guard let frameView = window.contentView?.superview else { return }
        presentation.showsVaultDoors = true
        curtain.frame = frameView.bounds
        curtain.onResize = { [weak self, weak curtain] in if let self, self.curtain === curtain { self.finish() } }
        frameView.addSubview(curtain, positioned: .above, relativeTo: nil)
        curtain.spareWindowControls(of: window)
        self.curtain = curtain
    }

    private func finish() {
        curtain?.onResize = nil
        curtain?.removeFromSuperview()
        curtain = nil
        presentation.showsVaultDoors = false
    }
}

/// The two doors, in the window's colour, and the padlock.
final class MacVaultCurtainView: NSView {
    let isOpening: Bool
    var onResize: (() -> Void)?
    private let left = CALayer()
    private let right = CALayer()
    private let padlock = MacPadlockLayer()
    private let padlockCentre: CGPoint

    init(isOpening: Bool, padlock centre: CGPoint) {
        padlockCentre = centre
        self.isOpening = isOpening
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        setAccessibilityElement(false)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // Whoever is quick can already type and click in an opened database, but not in one that is locking.
    override func hitTest(_ point: NSPoint) -> NSView? { isOpening ? nil : super.hitTest(point) }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = frame.size != newSize && superview != nil
        super.setFrameSize(newSize)
        // The doors no longer fit.
        if changed { onResize?() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview != nil { layOut() }
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    /// Holes for the close, minimize and zoom buttons, which stay where they are.
    func spareWindowControls(of window: NSWindow) {
        guard let layer else { return }
        let path = CGMutablePath()
        path.addRect(bounds)
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(kind), button.isHiddenOrHasHiddenAncestor == false else { continue }
            let rect = convert(button.bounds, from: button)
            let side = min(rect.width, rect.height)
            path.addEllipse(in: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side))
        }
        withoutActions {
            let mask = CAShapeLayer()
            mask.frame = bounds
            mask.path = path
            mask.fillRule = .evenOdd
            layer.mask = mask
        }
    }

    private func layOut() {
        guard let layer else { return }
        withoutActions {
            layer.masksToBounds = true
            let half = (bounds.width / 2).rounded()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                for (door, rect) in [(left, CGRect(x: 0, y: 0, width: half, height: bounds.height)),
                                     (right, CGRect(x: half, y: 0, width: bounds.width - half, height: bounds.height))] {
                    door.frame = rect
                    door.backgroundColor = MacLockedPageLayout<EmptyView, EmptyView>.background.cgColor
                    door.shadowColor = NSColor.black.cgColor
                    door.shadowOpacity = 0
                    door.shadowRadius = 12
                    door.shadowOffset = .zero
                    door.shadowPath = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
                    door.isHidden = isOpening == false
                    if door.superlayer == nil { layer.addSublayer(door) }
                }
            }
            padlock.position = padlockCentre
            // It takes over from the page's own at once.
            padlock.opacity = isOpening ? 1 : 0
            effectiveAppearance.performAsCurrentDrawingAppearance { padlock.setOpen(isOpening == false) }
            if padlock.superlayer == nil { layer.addSublayer(padlock) }
        }
    }

    /// The padlock moves in the first (unlocking) or the last (locking) third, while the doors stand still.
    func run(completion: @escaping @MainActor () -> Void) {
        guard let layer else { return completion() }
        let total = MacVaultDoors.duration
        let now = CACurrentMediaTime()
        let slide = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
        func animate(_ layer: CALayer, _ key: String, from: Any, to: Any, _ start: Double, _ end: Double, _ timing: CAMediaTimingFunction? = nil) {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.toValue = to
            animation.beginTime = layer.convertTime(now, from: nil) + start * total
            animation.duration = (end - start) * total
            animation.timingFunction = timing
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            layer.add(animation, forKey: "\(key) \(start)")
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { MainActor.assumeIsolated(completion) }
        for (door, distance) in [(left, -left.bounds.width - 1), (right, right.bounds.width + 1)] {
            door.isHidden = false
            door.shadowOpacity = 0.35
            if isOpening {
                animate(door, "transform.translation.x", from: 0, to: distance, 0.3, 1, slide)
            } else {
                animate(door, "transform.translation.x", from: distance, to: 0, 0, 0.7, slide)
            }
        }
        // Two fades of one key would hide each other, so they are one.
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = isOpening ? [1, 1, 0, 0] : [0, 0, 1, 1]
        fade.keyTimes = isOpening ? [0, 0.42, 0.75, 1] : [0, 0.4, 0.65, 1]
        fade.beginTime = padlock.convertTime(now, from: nil)
        fade.duration = total
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        padlock.add(fade, forKey: "fade")
        if isOpening { animate(padlock, "transform.scale", from: 1, to: 1.35, 0.36, 0.8, CAMediaTimingFunction(name: .easeOut)) }
        padlock.animate(isOpening: isOpening) { part, key, from, to in
            if isOpening {
                animate(part, key, from: from, to: to, 0.05, 0.3, CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1))
            } else {
                animate(part, key, from: from, to: to, 0.7, 0.9, CAMediaTimingFunction(name: .easeOut))
            }
        }
        // The page with the password appears where the doors met.
        if isOpening == false { animate(layer, "opacity", from: 1, to: 0, 1.05, 1.4) }
        CATransaction.commit()
    }
}

/// The unlock page's padlock for the doors: white on green, red when it has locked.
final class MacPadlockLayer: CALayer {
    private let body = CAShapeLayer()
    private let shackle = CAShapeLayer()

    override init() {
        super.init()
        bounds = CGRect(x: 0, y: 0, width: MacPadlock.side, height: MacPadlock.side)
        cornerRadius = MacPadlock.side / 2
        shadowOpacity = 0.25
        shadowRadius = 9
        shadowOffset = CGSize(width: 0, height: -4)
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        body.path = MacPadlock.body
        body.fillColor = .white
        body.position = middle
        shackle.path = MacPadlock.shackle
        shackle.strokeColor = .white
        shackle.fillColor = nil
        shackle.lineWidth = MacPadlock.lineWidth
        shackle.lineJoin = .round
        shackle.position = CGPoint(x: middle.x + MacPadlock.hinge.x, y: middle.y + MacPadlock.hinge.y)
        for part in [shackle, body] { addSublayer(part) }
    }

    override init(layer: Any) { super.init(layer: layer) }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Green, in the current appearance; only a finished lock is red.
    func setOpen(_ isOpen: Bool) {
        backgroundColor = NSColor.systemGreen.cgColor
        shadowColor = NSColor.systemGreen.cgColor
        shackle.transform = CATransform3DMakeRotation(isOpen ? MacPadlock.openAngle : 0, 0, 0, 1)
    }

    /// What changes when it opens or shuts.
    func animate(isOpening: Bool, _ add: (CALayer, String, Any, Any) -> Void) {
        if isOpening {
            add(shackle, "transform.rotation.z", CGFloat(0), MacPadlock.openAngle)
        } else {
            add(shackle, "transform.rotation.z", MacPadlock.openAngle, CGFloat(0))
            add(self, "backgroundColor", NSColor.systemGreen.cgColor, NSColor.systemRed.cgColor)
            add(self, "shadowColor", NSColor.systemGreen.cgColor, NSColor.systemRed.cgColor)
        }
    }
}
