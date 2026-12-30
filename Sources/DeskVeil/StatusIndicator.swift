import AppKit
import CoreGraphics
import VeilCore

/// Status badge shown only on covered displays while DeskVeil is active. It names the state for a few seconds,
/// then shrinks to a dot in the menu bar band. Hovering expands it, a click opens the settings, a drag moves it along the menu bar, and its close
/// button hides it until the veil ends.
///
/// Window-level physics:
/// - Placed at `.statusBar` (below `CoverCoordinator`'s `CGShieldingWindowLevel`), so physical displays
///   covered by DeskVeil stay 100% pure black and never reveal this badge.
/// - Keeps default `.readOnly` sharing so remote desktop clients (which exclude `sharingType = .none`
///   black covers) clearly show whether DeskVeil is currently protecting the physical monitors.
/// - Takes clicks, so it must stay small and out of app windows: remote clicks and AI automation share the
///   screen with it. It never becomes key, and closing it does not activate DeskVeil.
@MainActor
final class VeilStatusIndicator {
    private final class BadgePanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct Entry {
        var panel: BadgePanel
        var view: StatusBadgeView
    }

    static let announceDuration: TimeInterval = 4

    var onOpenSettings: ((NSScreen?) -> Void)?

    /// The owner moved the badge. Called once, when the drag ends.
    var onMove: (([String: Double]) -> Void)?
    /// Left edges the owner chose, as a share of the display width, by display UUID.
    var positions: [String: Double] = [:]

    private var entries: [CGDirectDisplayID: Entry] = [:]
    private var visibility = StatusBadgeVisibility()
    private var phase: PanelState.Phase = .idle
    private var hoveredID: CGDirectDisplayID?
    private var isAnnouncing = false
    private var announceTimer: Timer?

    func sync(enabled: Bool, phase next: PanelState.Phase, coveredDisplayIDs: Set<CGDirectDisplayID>) {
        // Authentication hides the badge and reports `.active`. Taking that for a new state would bring a badge
        // the owner closed back when the prompt is cancelled.
        if enabled || next == .idle { updateVisibility(next) }
        guard enabled, next != .idle, !coveredDisplayIDs.isEmpty, !visibility.isDismissed else {
            hideAll()
            return
        }
        // A display change passes through `.reconciling` and back; only a new state is worth announcing.
        if entries.isEmpty || (next != phase && next != .reconciling && phase != .reconciling) { announce() }
        phase = next

        let targets = Self.screens(for: coveredDisplayIDs)
        for (id, entry) in entries where targets[id] == nil {
            entry.panel.orderOut(nil)
            entries[id] = nil
        }
        for id in targets.keys where entries[id] == nil { entries[id] = makeEntry(id) }
        layout(targets)
    }

    /// The owner switched the badge on, which overrides closing it earlier in this veil.
    func undoDismissal() { visibility = StatusBadgeVisibility() }

    private func updateVisibility(_ next: PanelState.Phase) {
        switch next {
        case .idle: visibility.update(.idle)
        case .degraded: visibility.update(.inputOpen)
        case .active: visibility.update(.veiled)
        // Passes between two states, so it must not count as leaving open input.
        case .reconciling: break
        }
    }

    func hideAll() {
        announceTimer?.invalidate()
        announceTimer = nil
        isAnnouncing = false
        hoveredID = nil
        phase = .idle
        for entry in entries.values { entry.panel.orderOut(nil) }
        entries.removeAll()
    }

    private static func screens(for ids: Set<CGDirectDisplayID>) -> [CGDirectDisplayID: NSScreen] {
        var result: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  ids.contains(number.uint32Value) else { continue }
            result[number.uint32Value] = screen
        }
        return result
    }

    /// `CGDirectDisplayID` changes across reconnects; the UUID does not.
    private static func displayKey(_ id: CGDirectDisplayID) -> String {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return String(id) }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// One timer per announcement, none while the badge rests as a dot.
    private func announce() {
        isAnnouncing = true
        announceTimer?.invalidate()
        announceTimer = Timer.scheduledTimer(withTimeInterval: Self.announceDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isAnnouncing = false
                self.announceTimer = nil
                self.layout()
            }
        }
    }

    private func layout() {
        layout(Self.screens(for: Set(entries.keys)))
    }

    private func layout(_ targets: [CGDirectDisplayID: NSScreen]) {
        let dotColor: NSColor = switch phase {
        case .active: .systemGreen
        case .degraded: .systemOrange
        case .reconciling: .systemBlue
        case .idle: .secondaryLabelColor
        }
        for (id, screen) in targets {
            guard let entry = entries[id] else { continue }
            // Open input is a warning, so it keeps its words until the owner closes it.
            entry.view.update(text: UIStrings.statusIndicatorText(phase: phase), dotColor: dotColor,
                              expanded: isAnnouncing || phase == .degraded || hoveredID == id)
            let size = entry.view.badgeSize
            let bounds = screen.frame
            let placed = StatusBadgePlacement.frame(
                width: size.width, expandedWidth: entry.view.expandedWidth, height: size.height,
                screen: ScreenRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height),
                menuBarHeight: bounds.maxY - screen.visibleFrame.maxY,
                notchMinX: screen.safeAreaInsets.top > 0 ? screen.auxiliaryTopLeftArea.map { Double($0.maxX) } : nil,
                position: positions[Self.displayKey(id)]
            )
            let frame = CGRect(x: placed.x, y: placed.y, width: placed.width, height: placed.height)
            if entry.panel.frame != frame { entry.panel.setFrame(frame, display: true) }
            entry.panel.orderFrontRegardless()
        }
    }

    private func makeEntry(_ id: CGDirectDisplayID) -> Entry {
        let panel = BadgePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let view = StatusBadgeView()
        view.onOpen = { [weak self] in
            guard let self else { return }
            self.onOpenSettings?(Self.screens(for: [id])[id])
        }
        view.onClose = { [weak self] in
            self?.visibility.dismiss()
            self?.hideAll()
        }
        view.onHover = { [weak self] inside in
            guard let self, self.entries[id] != nil else { return }
            if inside {
                self.hoveredID = id
            } else if self.hoveredID == id {
                self.hoveredID = nil
            }
            self.layout()
        }
        view.onDrag = { [weak self] left in
            guard let self, let screen = Self.screens(for: [id])[id], screen.frame.width > 0 else { return }
            let share = (left - screen.frame.minX) / screen.frame.width
            self.positions[Self.displayKey(id)] = min(max(share, 0), 1)
            self.layout()
        }
        view.onDragEnd = { [weak self] in
            guard let self else { return }
            self.onMove?(self.positions)
        }
        panel.contentView = view
        return Entry(panel: panel, view: view)
    }
}

/// The badge's content. Shared by the live overlay and the preview snapshot renderer.
@MainActor
final class StatusBadgeView: NSVisualEffectView {
    private static let height: CGFloat = 20
    private static let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)

    private final class FirstClickButton: NSButton {
        // The panel is never key, so without this the first click would be dropped.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    var onOpen: () -> Void = {}
    var onClose: () -> Void = {}
    /// The left edge the drag asks for, in screen coordinates.
    var onDrag: (CGFloat) -> Void = { _ in }
    var onDragEnd: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }

    private(set) var badgeSize = CGSize(width: StatusBadgeView.height, height: StatusBadgeView.height)
    private(set) var expandedWidth = StatusBadgeView.height
    private var press: (pointer: CGFloat, left: CGFloat)?
    private var isDragging = false
    private let dot = NSView()
    private let label = NSTextField(labelWithString: "")
    private let closeButton = FirstClickButton()

    init() {
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: Self.height, height: Self.height)))
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        label.font = Self.font
        label.textColor = .labelColor
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8.5, weight: .semibold))
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(close)
        for view in [dot, label, closeButton] { addSubview(view) }

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(text: String, dotColor: NSColor, expanded: Bool) {
        label.stringValue = text
        label.isHidden = !expanded
        closeButton.isHidden = !expanded
        dot.layer?.backgroundColor = dotColor.cgColor
        toolTip = UIStrings.statusIndicatorOpenHint
        closeButton.toolTip = UIStrings.statusIndicatorCloseHint
        closeButton.setAccessibilityLabel(UIStrings.statusIndicatorCloseHint)
        setAccessibilityLabel("\(text). \(UIStrings.statusIndicatorOpenHint)")
        setAccessibilityChildren(expanded ? [closeButton] : [])

        let labelSize = label.intrinsicContentSize
        // The cell insets its text, so the intrinsic width alone can clip the last letter.
        let labelWidth = ceil(labelSize.width) + 4
        // The dot keeps its inset in both forms.
        dot.frame = CGRect(x: 6.5, y: 6.5, width: 7, height: 7)
        label.frame = CGRect(x: 19, y: ((Self.height - labelSize.height) / 2).rounded(), width: labelWidth, height: labelSize.height)
        closeButton.frame = CGRect(x: 19 + labelWidth + 2, y: 0, width: 22, height: Self.height)
        expandedWidth = closeButton.frame.maxX + 2
        badgeSize = CGSize(width: expanded ? expandedWidth : Self.height, height: Self.height)
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === closeButton ? hit : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        press = (window.convertPoint(toScreen: event.locationInWindow).x, window.frame.minX)
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let press else { return }
        let moved = window.convertPoint(toScreen: event.locationInWindow).x - press.pointer
        // A few points of travel are still a click.
        guard isDragging || abs(moved) > 4 else { return }
        isDragging = true
        onDrag(press.left + moved)
    }

    override func mouseUp(with event: NSEvent) {
        guard press != nil else { return }
        press = nil
        if isDragging {
            isDragging = false
            onDragEnd()
        } else if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onOpen()
        }
    }

    override func mouseEntered(with event: NSEvent) { onHover(true) }

    override func mouseExited(with event: NSEvent) {
        // Growing under the pointer can report an exit although the pointer is still inside.
        if let window, window.frame.contains(NSEvent.mouseLocation) { return }
        onHover(false)
    }

    override func accessibilityPerformPress() -> Bool {
        onOpen()
        return true
    }

    @objc private func close() { onClose() }
}
