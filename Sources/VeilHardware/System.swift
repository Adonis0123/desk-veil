import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Darwin
import Foundation
import IOKit.ps
import IOKit.pwr_mgt
import LocalAuthentication
import VeilCore

@objc private protocol KeyboardBrightnessClientMethods {
    @objc(brightnessForKeyboard:) func brightness(forKeyboard keyboard: UInt64) -> Float
    @objc(setBrightness:forKeyboard:) func setBrightness(_ brightness: Float, forKeyboard keyboard: UInt64) -> Bool
    @objc(isKeyboardBuiltIn:) func isKeyboardBuiltIn(_ keyboard: UInt64) -> Bool
}

/// The built-in keyboard backlight, through CoreBrightness' `KeyboardBrightnessClient`.
public final class KeyboardBacklight {
    private let client: KeyboardBrightnessClientMethods
    public let keyboardID: UInt64

    public enum Lookup {
        case found(KeyboardBacklight)
        /// The system listed its backlit keyboards, and there are none.
        case noBacklightHardware
        /// The lookup itself failed, so nothing is known about the keyboard.
        case unavailable(String)

        public var keyboard: KeyboardBacklight? {
            if case .found(let keyboard) = self { return keyboard }
            return nil
        }

        /// The same answer as a plain value, for the rules in `VeilCore`.
        public var reading: KeyboardLookup {
            switch self {
            case .found(let keyboard): .found(id: keyboard.keyboardID, level: Double(keyboard.brightness))
            case .noBacklightHardware: .noBacklightHardware
            case .unavailable(let reason): .unavailable(reason)
            }
        }
    }

    private init(client: KeyboardBrightnessClientMethods, keyboardID: UInt64) {
        self.client = client
        self.keyboardID = keyboardID
    }

    /// Only an empty list from the system means there is no backlit keyboard. A missing class, a missing
    /// method or no list at all says nothing about the hardware.
    public static func lookup() -> Lookup {
        guard PrivateSymbols.shared.hasKeyboardBrightnessClient,
              let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            return .unavailable("client_class_missing")
        }
        let object = type.init()
        let selector = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard object.responds(to: selector),
              object.responds(to: NSSelectorFromString("setBrightness:forKeyboard:")),
              object.responds(to: NSSelectorFromString("brightnessForKeyboard:")) else {
            return .unavailable("client_methods_missing")
        }
        guard let ids = object.perform(selector)?.takeRetainedValue() as? [NSNumber] else {
            return .unavailable("keyboard_list_unreadable")
        }
        // The class is not in any SDK header, so its methods are reached through a protocol of the same shape.
        let client = unsafeBitCast(object, to: KeyboardBrightnessClientMethods.self)
        let all = ids.map(\.uint64Value)
        let canAskBuiltIn = object.responds(to: NSSelectorFromString("isKeyboardBuiltIn:"))
        guard let chosen = (canAskBuiltIn ? all.first(where: client.isKeyboardBuiltIn) : nil) ?? all.first else {
            return .noBacklightHardware
        }
        return .found(KeyboardBacklight(client: client, keyboardID: chosen))
    }

    public var brightness: Float {
        client.brightness(forKeyboard: keyboardID)
    }

    @discardableResult
    public func set(_ value: Float) -> Bool {
        client.setBrightness(max(0, min(1, value)), forKeyboard: keyboardID)
    }
}

/// Keeps the Mac and its displays awake while veiled. A display that sleeps tears down the session's surfaces.
public final class PowerAssertions {
    /// Both are needed: the system assertion alone still lets the displays sleep.
    private static let required = [kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionTypePreventUserIdleSystemSleep]
    private var ids: [String: IOPMAssertionID] = [:]

    public init() {}

    /// True only when both assertions are held.
    public var isHeld: Bool { Self.required.allSatisfy { ids[$0] != nil } }

    /// Takes whichever assertion is missing. Safe to call again after a partial failure.
    @discardableResult
    public func hold(reason: String = "DeskVeil is veiling the displays") -> Bool {
        for type in Self.required where ids[type] == nil {
            var id: IOPMAssertionID = 0
            let result = IOPMAssertionCreateWithName(
                type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id
            )
            if result == kIOReturnSuccess { ids[type] = id }
        }
        return verifyLive()
    }

    /// Confirms every cached assertion ID is still active in `powerd` and prunes any that vanished.
    @discardableResult
    public func verifyLive() -> Bool {
        for type in Self.required {
            guard let id = ids[type] else { continue }
            guard let props = IOPMAssertionCopyProperties(id)?.takeRetainedValue() as? [String: Any],
                  let level = (props[kIOPMAssertionLevelKey] as? NSNumber)?.intValue,
                  level == Int(kIOPMAssertionLevelOn) else {
                ids.removeValue(forKey: type)
                continue
            }
        }
        return isHeld
    }

    /// Returns all currently active power assertions grouped with their owning process name,
    /// using `IOPMCopyAssertionsByProcess` so callers can ignore DeskVeil itself and keep-awake tools.
    public static func activeAssertionsByProcess() -> [DisplaySleepAssertionHolder] {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess,
              let byProcess = raw?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else {
            return []
        }
        var result: [DisplaySleepAssertionHolder] = []
        for (pidNum, assertions) in byProcess {
            let pid = pidNum.int32Value
            let name = processBasename(for: pid)
            for item in assertions {
                guard let type = item[kIOPMAssertionTypeKey as String] as? String else { continue }
                let level = (item[kIOPMAssertionLevelKey as String] as? NSNumber)?.intValue ?? 0
                result.append(DisplaySleepAssertionHolder(processName: name, pid: pid, assertionType: type, level: level))
            }
        }
        return result
    }

    private static func processBasename(for pid: Int32) -> String {
        var buffer = [UInt8](repeating: 0, count: 4096)
        guard pid > 0, proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        let path = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
        return URL(fileURLWithPath: path).lastPathComponent
    }

    public func release() {
        ids.values.forEach { IOPMAssertionRelease($0) }
        ids.removeAll()
    }

    deinit { release() }
}

/// Hides and shows the pointer for the whole session.
///
/// `CGDisplayHideCursor` only works for the frontmost app. DeskVeil is a background menu bar app, so it first
/// marks its WindowServer connection as allowed to set the cursor from the background.
public enum CursorControl {
    public static var canHideFromBackground: Bool { PrivateSymbols.shared.hasBackgroundCursor }

    /// False when the connection could not be marked, in which case a hide may not take effect.
    @discardableResult
    public static func allowBackgroundControl() -> Bool {
        guard let connection = PrivateSymbols.shared.mainConnectionID,
              let setProperty = PrivateSymbols.shared.setConnectionProperty else { return false }
        let id = connection()
        return setProperty(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0
    }

    /// True when the system counted the hide. Only then is a matching `show` owed.
    public static func hide() -> Bool {
        CGDisplayHideCursor(CGMainDisplayID()) == .success
    }

    public static func show() -> Bool {
        CGDisplayShowCursor(CGMainDisplayID()) == .success
    }

    public static var canReadVisibility: Bool { PrivateSymbols.shared.cursorIsVisible != nil }

    /// WindowServer's own account of the pointer. Nil when it cannot be asked.
    public static var isVisible: Bool? { PrivateSymbols.shared.cursorIsVisible.map { $0() != 0 } }

    /// Whether the pointer is on `display`. Nil when its position cannot be read.
    public static func isOn(_ display: CGDirectDisplayID) -> Bool? {
        guard let point = CGEvent(source: nil)?.location else { return nil }
        let bounds = CGDisplayBounds(display)
        return DisplayRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
            .contains(x: point.x, y: point.y)
    }

    /// Puts the pointer in the middle of `display`. Posts no event, so nothing is clicked or dragged.
    public static func center(on display: CGDirectDisplayID) {
        let bounds = CGDisplayBounds(display)
        CGWarpMouseCursorPosition(CGPoint(x: bounds.midX, y: bounds.midY))
    }
}

/// Permission and environment facts read without prompting. None of these calls can raise a system dialog.
public enum PermissionProbe {
    public static var accessibility: Bool { AXIsProcessTrusted() }
    public static var screenCapture: Bool { CGPreflightScreenCaptureAccess() }
    public static var secureInput: Bool { IsSecureEventInputEnabled() }

    public static var ownerAuthentication: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    public static var biometry: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }
}

/// Reads the active macOS power source's display/system sleep timer (in minutes) without spawning `pmset`.
public enum SystemDisplaySleep {
    public static func effectiveMinutes() -> Int? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() as? String else {
            return nil
        }
        let path = "/Library/Preferences/com.apple.PowerManagement.plist"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let profile = (plist[source] as? [String: Any])
                ?? ((plist["Custom Profile"] as? [String: Any])?[source] as? [String: Any]) else {
            return nil
        }
        let display = (profile["Display Sleep Timer"] as? NSNumber)?.intValue
        let system = (profile["System Sleep Timer"] as? NSNumber)?.intValue
        return IdleVeilPolicy.effectiveSleepMinutes(displaySleep: display, systemSleep: system)
    }
}

/// Reads whether the current macOS GUI session is locked or switched off the console.
public enum SystemSession {
    public static func current() -> SystemSessionState {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return .unknown }
        let locked = (dict["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue
            ?? (dict["CGSSessionScreenIsLocked"] as? Bool)
        let onConsole = (dict[kCGSessionOnConsoleKey as String] as? NSNumber)?.boolValue
            ?? (dict[kCGSessionOnConsoleKey as String] as? Bool)
        return SystemSessionState.parse(screenLocked: locked, onConsole: onConsole)
    }
}
