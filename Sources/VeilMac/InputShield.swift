import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import VeilCore

/// Blocks physical keyboard, pointer and media-key input while letting synthetic events through.
///
/// The decision itself lives in `VeilCore.InputPolicy`; this class only feeds it events from a `CGEventTap`.
@MainActor
public final class InputShield {
    public enum Location: String, Sendable {
        case hid
        case session
    }

    public var policy = InputPolicy()
    /// The session the tap is shielding. A reveal is queued together with this value, so the receiver can
    /// tell a reveal meant for a session that has since ended from one meant for the session armed now.
    public var sessionID: String?
    /// Called on the main thread, after the triggering event has been swallowed. The second argument is the
    /// session that was shielded when the key was pressed.
    public var onReveal: ((RevealTrigger, String?) -> Void)?
    public private(set) var location: Location?

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    public init() {}

    public var isActive: Bool {
        guard let tap else { return false }
        return CGEvent.tapIsEnabled(tap: tap)
    }

    /// Event types by raw value, so `NX_SYSDEFINED` (14) and gesture types without Swift names are included.
    private static func mask(_ types: [UInt32]) -> CGEventMask {
        types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1)) }
    }

    private static let standardTypes: [UInt32] = [1, 2, 3, 4, 5, 6, 7, 10, 11, 12, 14, 22, 23, 24, 25, 26, 27]
    private static let gestureTypes: [UInt32] = [18, 19, 20, 29, 30, 31, 32, 34]

    /// Starts the tap. False when Accessibility is not granted or the system refuses the tap.
    ///
    /// The permission is only read here. Creating a tap without it would make macOS show its permission
    /// dialog over a display that is about to go black.
    @discardableResult
    public func start() -> Bool {
        if isActive { return true }
        stop()
        guard AXIsProcessTrusted() else { return false }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let attempts: [(CGEventTapLocation, Location, [UInt32])] = [
            (.cghidEventTap, .hid, Self.standardTypes + Self.gestureTypes),
            (.cghidEventTap, .hid, Self.standardTypes),
            (.cgSessionEventTap, .session, Self.standardTypes),
        ]
        for (tapLocation, label, types) in attempts {
            guard let created = CGEvent.tapCreate(
                tap: tapLocation, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: Self.mask(types), callback: inputShieldCallback, userInfo: context
            ) else { continue }
            let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            CGEvent.tapEnable(tap: created, enable: true)
            tap = created
            source = runLoopSource
            location = label
            return true
        }
        return false
    }

    public func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
        location = nil
    }

    /// True when the event must be swallowed.
    fileprivate func handle(type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS disables a tap that answers slowly. Without re-enabling, physical input would flow again.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let kind: InputEventKind
        switch type.rawValue {
        case 10: kind = .keyDown
        case 11: kind = .keyUp
        case 12: kind = .flagsChanged
        case 14: kind = .systemDefined
        case 22: kind = .scroll
        case 1...7, 23...27: kind = .pointer
        default: kind = .other
        }
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let input = InputEvent(
            kind: kind,
            keyCode: keyCode,
            sourcePID: event.getIntegerValueField(.eventSourceUnixProcessID),
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            timestamp: ProcessInfo.processInfo.systemUptime,
            // The raw flags carry one bit per physical modifier key, which the policy needs to tell a release
            // of one Command key from a press while the other is held.
            rawFlags: event.flags.rawValue
        )
        switch policy.decide(input) {
        case .pass:
            return false
        case .swallow:
            return true
        case .unlock:
            // The reveal restores hardware and can take a while. The tap callback must return first.
            let origin = sessionID
            Task { @MainActor [weak self] in self?.onReveal?(.owner, origin) }
            return true
        case .emergency:
            let origin = sessionID
            Task { @MainActor [weak self] in self?.onReveal?(.emergency, origin) }
            return true
        }
    }
}

private func inputShieldCallback(
    _ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent, _ context: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let context else { return Unmanaged.passUnretained(event) }
    // The tap's run-loop source is on the main run loop, so this always runs on the main thread.
    nonisolated(unsafe) let shieldPointer = context
    nonisolated(unsafe) let tapped = event
    let swallow = MainActor.assumeIsolated {
        Unmanaged<InputShield>.fromOpaque(shieldPointer).takeUnretainedValue().handle(type: type, event: tapped)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// What is known about a shortcut after registering it. No finding is not proof that the shortcut is free:
/// ordinary registrations and event taps of other apps are invisible (F-30).
public struct HotkeyStanding: Equatable, Sendable {
    /// Why pressing the shortcut does nothing. The raw value is the reason token of the `toggle.key` check.
    public enum Fault: String, Sendable {
        case registrationFailed = "registration_failed"
        case heldByAnotherApp = "held_by_another_app"
    }

    public var fault: Fault?
    /// The same keys are an enabled macOS shortcut. DeskVeil's still registers, and either may win.
    public var isMacOSShortcut = false

    public init() {}
}

/// Global shortcuts through Carbon hot keys, which need no privacy permission.
@MainActor
public final class HotkeyMonitor {
    private var handlers: [UInt32: () -> Void] = [:]
    private var references: [UInt32: EventHotKeyRef] = [:]
    private var eventHandler: EventHandlerRef?
    private static let signature: OSType = 0x4456_454C  // "DVEL"

    public init() {}

    public static func carbonModifiers(_ modifiers: Hotkey.Modifiers) -> UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        if modifiers.contains(.shift) { result |= UInt32(shiftKey) }
        if modifiers.contains(.option) { result |= UInt32(optionKey) }
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        return result
    }

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotkeyCallback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
    }

    /// Registers like `register` and reports who else uses the combination. The shortcut is gone for the moment
    /// this takes, so never call it while a veil session depends on it.
    ///
    /// The registration is kept when another app holds the keys: it starts to work once that app lets go (F-30).
    public func registerChecked(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) -> HotkeyStanding {
        // WHY: The probe cannot tell this process's own registration from another app's.
        unregister(id: id)
        let chord = HotkeyChord(keyCode: keyCode, modifiers: modifiers)
        let isHeld = HotkeyConflict.isHeldExclusively(chord)
        let isRegistered = register(id: id, keyCode: keyCode, modifiers: modifiers, handler: handler)
        var standing = HotkeyStanding()
        if isHeld {
            standing.fault = .heldByAnotherApp
        } else if !isRegistered {
            standing.fault = .registrationFailed
        } else {
            // A list macOS would not give says nothing, so nothing is shown.
            standing.isMacOSShortcut = HotkeyConflict.systemChords()?.contains(chord) ?? false
        }
        return standing
    }

    /// False when the system refused. True does not mean the key press arrives: see `registerChecked`.
    @discardableResult
    public func register(id: UInt32, keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) -> Bool {
        unregister(id: id)
        installHandlerIfNeeded()
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        references[id] = reference
        handlers[id] = handler
        return true
    }

    public func unregister(id: UInt32) {
        if let reference = references[id] { UnregisterEventHotKey(reference) }
        references[id] = nil
        handlers[id] = nil
    }

    fileprivate func fire(_ id: UInt32) {
        handlers[id]?()
    }
}

private func hotkeyCallback(_ next: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var hotkey = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkey)
    guard status == noErr else { return status }
    let id = hotkey.id
    nonisolated(unsafe) let monitorPointer = context
    // Carbon delivers hot keys on the main thread's event loop.
    MainActor.assumeIsolated {
        Unmanaged<HotkeyMonitor>.fromOpaque(monitorPointer).takeUnretainedValue().fire(id)
    }
    return noErr
}
