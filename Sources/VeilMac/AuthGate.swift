import AppKit
import CoreGraphics
import LocalAuthentication
import VeilCore

/// The black surface behind the system authentication prompt. Like the covers it reports itself non-opaque
/// and fills with black (F-01, F-02); unlike them it can leave one rectangle clear for the prompt to show through.
final class AuthHostView: NSView {
    private var hole: CGRect?

    override var isOpaque: Bool { false }
    override var isFlipped: Bool { false }

    func setHole(_ rect: CGRect?) {
        guard rect != hole else { return }
        hole = rect
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setBlendMode(.copy)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(bounds)
        guard let hole else { return }
        // Rounded like the prompt itself, so its corners do not show the desktop behind it.
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0))
        context.addPath(CGPath(roundedRect: hole, cornerWidth: AuthGate.holeCornerRadius, cornerHeight: AuthGate.holeCornerRadius, transform: nil))
        context.fillPath()
    }
}

/// The host can become key, unlike a cover: while it is key, keys pressed before the system prompt is up go to
/// DeskVeil and not to whichever app was frontmost when the veil came down.
final class AuthHostPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Asks the owner for Touch ID or the login password before a reveal.
///
/// The prompt is a system window that DeskVeil can neither draw nor raise. So the display it appears on gets a
/// host: a black window at the same shielding level as the covers. The host goes up before that display's
/// cover is withdrawn and stays until the cover is back, so the display is never bare. Once the prompt's window
/// is found, the host clears exactly that rectangle. Everything else on the display stays black, whatever level
/// its window is on.
@MainActor
public final class AuthGate {
    private var context: LAContext?
    private var host: NSPanel?
    private var hostView: AuthHostView?
    private var display: CGDirectDisplayID = 0
    private var timeout: Timer?
    private var tracker: Timer?
    private var generation = 0
    private var screenObserver: NSObjectProtocol?
    /// The app that was frontmost before the host took the keyboard. It gets the keyboard back afterwards,
    /// so agents keep typing into the app they were driving.
    private var previousApp: NSRunningApplication?
    private var promptActive = false

    /// Called when the system prompt's window is found, and again when it is lost. Physical input is let
    /// through to the prompt only while this last reported true.
    public var onPromptActive: ((Bool) -> Void)?

    /// Called ten times a second while a prompt is running.
    public var onTrack: (() -> Void)?

    /// How long an unanswered prompt may stay up before the session returns to blackout.
    public static let promptTimeout: TimeInterval = 60
    static let holeCornerRadius: CGFloat = 22
    /// Where the system keeps the processes that draw its authentication prompts. Only windows of processes
    /// under these SIP-protected paths get a clear rectangle.
    private static let promptOwners = [
        "/System/Library/Frameworks/LocalAuthentication.framework/",
        "/System/Library/Frameworks/Security.framework/",
    ]

    public init() {}

    public var isRunning: Bool { context != nil }
    public var isHostVisible: Bool { host != nil }

    /// Shows the host on `display`, fully black. False when the display has no usable frame.
    @discardableResult
    public func present(on display: CGDirectDisplayID) -> Bool {
        dismiss()
        let frame = CoverCoordinator.cocoaFrame(of: display)
        guard frame.width > 0, frame.height > 0 else { return false }
        let panel = AuthHostPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.sharingType = .none
        // `ignoresMouseEvents` stays unset on purpose. WindowServer then goes by the pixels: the black swallows
        // clicks, the clear rectangle lets them through to the prompt. Setting it, even to false, makes the clear
        // rectangle swallow them too, and "Use Password" cannot be clicked (F-29).
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let content = AuthHostView(frame: CGRect(origin: .zero, size: frame.size))
        let label = NSTextField(labelWithString: "DeskVeil is locked. Use Touch ID or your password to reveal.")
        label.textColor = NSColor(white: 0.55, alpha: 1)
        label.font = .systemFont(ofSize: 15, weight: .medium)
        label.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -96),
        ])
        panel.contentView = content
        panel.setFrame(frame, display: true)
        // DeskVeil takes the keyboard before the prompt is asked for. `orderFrontRegardless` alone would leave
        // the key window with the app underneath, which would then receive whatever is typed too early.
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier == getpid() ? nil : frontmost
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        host = panel
        hostView = content
        self.display = display
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refit() }
        }
        return true
    }

    /// Fits the host to its display again. Called the moment the layout or resolution changes: the clear
    /// rectangle is closed first, because where it was says nothing about where the prompt is now.
    public func refit() {
        guard let host, let hostView else { return }
        hostView.setHole(nil)
        let frame = CoverCoordinator.cocoaFrame(of: display)
        guard frame.width > 0, frame.height > 0 else {
            reportPrompt(false)
            return
        }
        if host.frame != frame {
            host.setFrame(frame, display: true)
            hostView.frame = CGRect(origin: .zero, size: frame.size)
        }
        hostView.displayIfNeeded()
        if tracker != nil { trackPrompt() }
    }

    private func reportPrompt(_ active: Bool) {
        guard active != promptActive else { return }
        promptActive = active
        onPromptActive?(active)
    }

    /// Starts the prompt. `completion` runs once on the main thread; cancelling, failing and timing out all
    /// report false. The host stays up afterwards until `dismiss`, so the caller can put the cover back first.
    public func authenticate(completion: @escaping @MainActor (Bool) -> Void) {
        stopPrompt()
        generation += 1
        let current = generation
        let context = LAContext()
        context.localizedCancelTitle = "Stay Veiled"
        self.context = context

        let finish: @MainActor (Bool) -> Void = { [weak self] success in
            guard let self, self.generation == current, self.context != nil else { return }
            self.stopPrompt()
            completion(success)
        }
        timeout = Timer.scheduledTimer(withTimeInterval: Self.promptTimeout, repeats: false) { _ in
            MainActor.assumeIsolated { finish(false) }
        }
        // Ten window-list reads a second while a prompt is up, none otherwise.
        tracker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.trackPrompt()
                self?.onTrack?()
            }
        }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "reveal the displays") { success, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { finish(success) }
            }
        }
    }

    private static func isPromptOwner(_ pid: pid_t) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
        let path = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        return promptOwners.contains(where: path.hasPrefix)
    }

    /// Finds the prompt's window and clears that rectangle of the host. Reads window owners and bounds only,
    /// which needs no Screen Recording permission.
    ///
    /// The rectangle is cleared for exactly one window. With none, or with more than one, the host stays black
    /// (`PromptCutout`): joining two windows into one rectangle would also clear the desktop between them.
    private func trackPrompt() {
        guard let hostView else { return }
        let bounds = CGDisplayBounds(display)
        var candidates: [DisplayRect] = []
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(), Self.isPromptOwner(pid),
                  let raw = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: raw as CFDictionary) else { continue }
            candidates.append(DisplayRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
        }
        let chosen = PromptCutout.select(
            candidates: candidates,
            display: DisplayRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
        )
        // Window bounds have a top-left origin across all displays; the view's origin is its bottom-left corner.
        hostView.setHole(chosen.map {
            CGRect(x: $0.x - bounds.minX, y: bounds.maxY - ($0.y + $0.height), width: $0.width, height: $0.height).insetBy(dx: 1, dy: 1)
        })
        reportPrompt(chosen != nil)
    }

    private func stopPrompt() {
        timeout?.invalidate()
        timeout = nil
        tracker?.invalidate()
        tracker = nil
        context?.invalidate()
        context = nil
        hostView?.setHole(nil)
        reportPrompt(false)
    }

    /// Takes the host down. Call it after the cover is back, or after the reveal has finished.
    public func dismiss() {
        generation += 1
        stopPrompt()
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        host?.orderOut(nil)
        if host != nil, NSApp.isActive, let previousApp, !previousApp.isTerminated { previousApp.activate() }
        previousApp = nil
        host = nil
        hostView = nil
    }

    /// Ends a running prompt and removes the host without reporting a result.
    public func cancel() {
        dismiss()
    }
}
