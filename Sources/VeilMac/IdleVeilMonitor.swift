import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import VeilCore
import VeilHardware

/// Watches for physical human inactivity (ignoring synthetic AI agent `CGEventPost` input when permitted)
/// and triggers DeskVeil after a 5-second cancelable countdown.
@MainActor
public final class IdleVeilMonitor {
    public var onTrigger: (() -> Void)?
    public var onStateChange: (() -> Void)?
    public var isVeiled: () -> Bool = { false }

    public private(set) var usesPhysicalFilter = false
    public private(set) var activeMediaHolder: String?

    private var config = IdleVeilConfig()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var lastPhysicalInputAt: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastPointerPoint: CGPoint?
    private var wasVeiled = false
    private var countdownPanel: NSPanel?
    private var countdownLabel: NSTextField?
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []

    private static let monitoredEvents: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 10, 12, 22, 25, 26, 27]

    public init() {}

    public func start(config: IdleVeilConfig) {
        installWakeObservers()
        update(config: config)
    }

    public func update(config newConfig: IdleVeilConfig) {
        let changed = config != newConfig
        config = newConfig
        if config.timeout == .off {
            stopMonitoring()
            if changed { onStateChange?() }
            return
        }
        resetIdleClock()
        ensureTapIfPermitted()
        startTimerIfNeeded()
        if changed { onStateChange?() }
    }

    public func resetIdleClock() {
        lastPhysicalInputAt = ProcessInfo.processInfo.systemUptime
        dismissCountdown()
    }

    public func stop() {
        stopMonitoring()
        workspaceTokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        distributedTokens.forEach(DistributedNotificationCenter.default().removeObserver)
        workspaceTokens.removeAll()
        distributedTokens.removeAll()
    }

    private func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        stopTap()
        dismissCountdown()
        activeMediaHolder = nil
    }

    private func installWakeObservers() {
        guard workspaceTokens.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceTokens.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resetIdleClock() }
            })
        }
        distributedTokens.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetIdleClock() }
        })
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private static func mask(_ types: [UInt32]) -> CGEventMask {
        types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
    }

    private func ensureTapIfPermitted() {
        if let tap, CGEvent.tapIsEnabled(tap: tap) {
            usesPhysicalFilter = true
            return
        }
        stopTap()
        // Never prompt for a privacy permission automatically: only attach a passive tap if already trusted.
        guard PermissionProbe.accessibility || CGPreflightListenEventAccess() else {
            usesPhysicalFilter = false
            return
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for location: CGEventTapLocation in [.cgSessionEventTap, .cghidEventTap] {
            guard let created = CGEvent.tapCreate(
                tap: location, place: .tailAppendEventTap, options: .listenOnly,
                eventsOfInterest: Self.mask(Self.monitoredEvents),
                callback: idleVeilTapCallback, userInfo: context
            ) else { continue }
            let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            CGEvent.tapEnable(tap: created, enable: true)
            tap = created
            source = runLoopSource
            usesPhysicalFilter = true
            return
        }
        usesPhysicalFilter = false
    }

    private func stopTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
        usesPhysicalFilter = false
    }

    fileprivate func handleEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        // Only physical HID hardware (PID 0) resets the human idle clock; AI agent CGEventPost (PID > 0) is ignored.
        guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return }
        if type == .mouseMoved {
            let point = event.location
            if let previous = lastPointerPoint,
               !IdleVeilPolicy.isSignificantPointerMove(dx: Double(point.x - previous.x), dy: Double(point.y - previous.y)) {
                return
            }
            lastPointerPoint = point
        }
        lastPhysicalInputAt = ProcessInfo.processInfo.systemUptime
        if countdownPanel != nil { dismissCountdown() }
    }

    private func currentIdleSeconds() -> TimeInterval {
        if usesPhysicalFilter {
            return max(0, ProcessInfo.processInfo.systemUptime - lastPhysicalInputAt)
        }
        if let any = CGEventType(rawValue: ~UInt32(0)) {
            return max(0, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any))
        }
        return 0
    }

    private func tick() {
        guard config.timeout != .off else {
            stopMonitoring()
            return
        }
        let veiled = isVeiled()
        if wasVeiled && !veiled {
            // Reset immediately after a manual or lock-induced reveal so we do not re-veil right away.
            resetIdleClock()
        }
        wasVeiled = veiled
        if veiled {
            dismissCountdown()
            return
        }

        // Refresh tap availability in case Accessibility was just granted.
        if !usesPhysicalFilter { ensureTapIfPermitted() }

        let locked = SystemSession.current().isLocked
        let secure = PermissionProbe.secureInput
        let media: String? = config.pauseDuringMedia
            ? IdleVeilPolicy.activeMediaHolder(in: PowerAssertions.activeAssertionsByProcess(), ownPID: getpid())
            : nil
        if media != activeMediaHolder {
            activeMediaHolder = media
            onStateChange?()
        }

        let decision = IdleVeilPolicy.evaluate(
            config: config,
            idleSeconds: currentIdleSeconds(),
            isVeiled: veiled,
            isLocked: locked,
            secureInput: secure,
            mediaHolder: media
        )
        switch decision {
        case .disabled, .waiting, .paused:
            dismissCountdown()
        case .countdown(let secondsLeft):
            showCountdown(secondsLeft: secondsLeft)
        case .trigger:
            dismissCountdown()
            lastPhysicalInputAt = ProcessInfo.processInfo.systemUptime
            onTrigger?()
        }
    }

    // MARK: Gentle non-activating countdown HUD (excluded from AI screen capture)

    private func showCountdown(secondsLeft: Int) {
        let isChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        let message = isChinese
            ? "\(secondsLeft) 秒后自动黑屏 · 移动鼠标取消"
            : "Veiling displays in \(secondsLeft)s · move mouse to cancel"
        if let label = countdownLabel, let panel = countdownPanel {
            label.stringValue = message
            panel.orderFrontRegardless()
            return
        }
        let width: CGFloat = 336
        let height: CGFloat = 44
        let screenFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
        let origin = CGPoint(x: screenFrame.midX - width / 2, y: screenFrame.minY + 48)
        let panel = NSPanel(
            contentRect: CGRect(origin: origin, size: CGSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        // Never leak the countdown HUD into AI agent screenshots or steal clicks/focus.
        panel.sharingType = .none
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let container = NSVisualEffectView(frame: CGRect(origin: .zero, size: CGSize(width: width, height: height)))
        container.material = .hudWindow
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true

        let label = NSTextField(labelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])

        panel.contentView = container
        panel.orderFrontRegardless()
        countdownPanel = panel
        countdownLabel = label
    }

    private func dismissCountdown() {
        countdownPanel?.orderOut(nil)
        countdownPanel = nil
        countdownLabel = nil
    }
}

private func idleVeilTapCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    nonisolated(unsafe) let monitorPointer = context
    nonisolated(unsafe) let tapped = event
    MainActor.assumeIsolated {
        Unmanaged<IdleVeilMonitor>.fromOpaque(monitorPointer).takeUnretainedValue().handleEvent(type: type, event: tapped)
    }
    return Unmanaged.passUnretained(event)
}
