import AppKit
import CoreGraphics
import VeilCore

/// Reports display hotplug, re-arrangement, mirroring changes, wake and system lock events.
@MainActor
public final class DisplayObserver {
    public var onTopologyChange: (() -> Void)?
    public var onWake: (() -> Void)?
    public var onSystemLock: ((LockInterruptTrigger) -> Void)?

    private var defaultTokens: [NSObjectProtocol] = []
    private var workspaceTokens: [NSObjectProtocol] = []
    private var distributedTokens: [NSObjectProtocol] = []
    private var registered = false

    public init() {}

    public func start() {
        guard !registered else { return }
        registered = true
        // The CoreGraphics callback fires before AppKit refreshes `NSScreen.screens`, which is what lets a new
        // display be covered at once.
        CGDisplayRegisterReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())

        let center = NotificationCenter.default
        defaultTokens.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTopologyChange?() }
        })
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            workspaceTokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onWake?() }
            })
        }
        workspaceTokens.append(workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSystemLock?(.sessionResigned) }
        })
        workspaceTokens.append(workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSystemLock?(.screensSlept) }
        })
        let distributed = DistributedNotificationCenter.default()
        distributedTokens.append(distributed.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onSystemLock?(.screenLocked) }
        })
        distributedTokens.append(distributed.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onWake?() }
        })
    }

    public func stop() {
        guard registered else { return }
        registered = false
        CGDisplayRemoveReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())
        defaultTokens.forEach(NotificationCenter.default.removeObserver)
        workspaceTokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        distributedTokens.forEach(DistributedNotificationCenter.default().removeObserver)
        defaultTokens.removeAll()
        workspaceTokens.removeAll()
        distributedTokens.removeAll()
    }

    fileprivate func reconfigured() {
        onTopologyChange?()
    }
}

private func displayReconfigured(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ context: UnsafeMutableRawPointer?) {
    // The "begin" call precedes the change. Only the call after it describes the new layout.
    guard !flags.contains(.beginConfigurationFlag), let context else { return }
    let address = UInt(bitPattern: context)
    DispatchQueue.main.async {
        guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
        Unmanaged<DisplayObserver>.fromOpaque(pointer).takeUnretainedValue().reconfigured()
    }
}
