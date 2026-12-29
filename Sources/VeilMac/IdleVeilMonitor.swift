import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import VeilCore
import VeilHardware

/// Watches for physical human inactivity (ignoring synthetic AI agent `CGEventPost` input when permitted)
/// and triggers DeskVeil after a 5-second cancelable countdown.
///
/// Power discipline: after any physical HID event outside the 5s countdown, the passive event tap pauses for
/// a short bounded cooldown (`tapCooldownSeconds`) so normal mouse movement causes near-zero WindowServer IPC
/// wakeups, and power-assertion polling only runs near the trigger window or while the popover is open.
@MainActor
public final class IdleVeilMonitor {
    public var onTrigger: (() -> Void)?
    public var onStateChange: (() -> Void)?
    public var isVeiled: () -> Bool = { false }
    public var isPanelVisible: () -> Bool = { false }
    public var useChineseHUD: () -> Bool = {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
    }

    public private(set) var usesPhysicalFilter = false
    public private(set) var activeMediaHolder: String?

    private var config = IdleVeilConfig()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var tapCoolingDown = false
    private var tapResumeTimer: Timer?
    private var timer: Timer?
    private var currentPollInterval: TimeInterval = 0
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
        scheduleTimer(interval: IdleVeilPolicy.pollIntervalSeconds(remaining: config.timeout.seconds))
        if changed { onStateChange?() }
    }

    public func resetIdleClock() {
        lastPhysicalInputAt = ProcessInfo.processInfo.systemUptime
        dismissCountdown()
    }

    /// Runs one immediate evaluation (e.g. when the menu bar panel opens so media-pause status is fresh).
    public func refreshNow() {
        guard config.timeout != .off else { return }
        tick()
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
        currentPollInterval = 0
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

    private func scheduleTimer(interval: TimeInterval) {
        guard timer == nil || abs(currentPollInterval - interval) > 0.05 else { return }
        timer?.invalidate()
        currentPollInterval = interval
        let next = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        next.tolerance = interval >= 5 ? 0.5 : 0.1
        timer = next
    }

    private static func mask(_ types: [UInt32]) -> CGEventMask {
        types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
    }

    private func ensureTapIfPermitted() {
        if let tap {
            if tapCoolingDown || CGEvent.tapIsEnabled(tap: tap) {
                usesPhysicalFilter = true
                return
            }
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
            tapCoolingDown = false
            usesPhysicalFilter = true
            return
        }
        usesPhysicalFilter = false
    }

    private func pauseTapForCooldown() {
        guard let tap, countdownPanel == nil, !tapCoolingDown else { return }
        let cooldown = IdleVeilPolicy.tapCooldownSeconds(for: config.timeout)
        guard cooldown > 0 else { return }
        tapCoolingDown = true
        CGEvent.tapEnable(tap: tap, enable: false)
        tapResumeTimer?.invalidate()
        let resume = Timer.scheduledTimer(withTimeInterval: cooldown, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeTapFromCooldown() }
        }
        resume.tolerance = min(0.5, cooldown * 0.1)
        tapResumeTimer = resume
    }

    private func resumeTapFromCooldown() {
        tapResumeTimer?.invalidate()
        tapResumeTimer = nil
        tapCoolingDown = false
        if let tap, config.timeout != .off {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func stopTap() {
        tapResumeTimer?.invalidate()
        tapResumeTimer = nil
        tapCoolingDown = false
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
            if let tap, !tapCoolingDown { CGEvent.tapEnable(tap: tap, enable: true) }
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
        if countdownPanel != nil {
            dismissCountdown()
        } else {
            pauseTapForCooldown()
        }
    }

    private func currentIdleSeconds() -> TimeInterval {
        if usesPhysicalFilter {
            return max(0, ProcessInfo.processInfo.systemUptime - lastPhysicalInputAt)
        }
        if let any = CGEventType(rawValue: ~UInt32(0)) {
            // The system knows nothing of `resetIdleClock`. Without the cap, a reveal from a remote shell would be
            // followed by the next veil at once.
            let sinceReset = ProcessInfo.processInfo.systemUptime - lastPhysicalInputAt
            return max(0, min(sinceReset, CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)))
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
            resumeTapFromCooldown()
        }
        wasVeiled = veiled
        if veiled {
            dismissCountdown()
            // Pause the passive event tap while veiled so synthetic AI input does not wake this monitor.
            if let tap, CGEvent.tapIsEnabled(tap: tap) {
                tapResumeTimer?.invalidate()
                tapResumeTimer = nil
                tapCoolingDown = false
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            scheduleTimer(interval: 5.0)
            return
        }

        // Refresh tap availability in case Accessibility was just granted or we just unveiled.
        if !usesPhysicalFilter {
            ensureTapIfPermitted()
        } else if let tap, !tapCoolingDown, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
        }

        let idle = currentIdleSeconds()
        let remaining = max(0, config.timeout.seconds - idle)

        // During the final 15s window make sure the passive tap is awake for instant cancellation.
        if remaining <= 15, tapCoolingDown { resumeTapFromCooldown() }

        let panelOpen = isPanelVisible()
        let shouldCheckMedia = config.pauseDuringMedia
            && IdleVeilPolicy.shouldPollMediaAssertions(remaining: remaining, panelVisible: panelOpen)
        let media: String?
        if shouldCheckMedia {
            media = IdleVeilPolicy.activeMediaHolder(in: PowerAssertions.activeAssertionsByProcess(), ownPID: getpid())
        } else if !config.pauseDuringMedia {
            media = nil
        } else {
            // Outside the final 15s window and with the panel closed, skip polling and clear stale UI badges.
            media = nil
        }
        if media != activeMediaHolder {
            activeMediaHolder = media
            if panelOpen { onStateChange?() }
        }

        // While a video holds auto-veil back, the next decision is as far away as the pause limit.
        let untilTrigger = IdleVeilPolicy.triggerThreshold(config: config, mediaHolder: media).map { max(0, $0 - idle) }
        // The normal deadline still gets fine steps, so a video that ends just before it leaves a countdown.
        let next = min(untilTrigger ?? .infinity, remaining > 0 ? remaining : .infinity)
        scheduleTimer(interval: IdleVeilPolicy.pollIntervalSeconds(remaining: next))

        // Far from trigger: no need to query CGSession or SecureInput until approaching countdown.
        guard remaining <= 15 else {
            dismissCountdown()
            return
        }

        let locked = SystemSession.current().isLocked
        let secure = PermissionProbe.secureInput

        let decision = IdleVeilPolicy.evaluate(
            config: config,
            idleSeconds: idle,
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
        let message = useChineseHUD()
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
