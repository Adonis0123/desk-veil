import Foundation

public enum InputEventKind: Sendable {
    case keyDown
    case keyUp
    case flagsChanged
    case pointer
    case scroll
    /// `NX_SYSDEFINED`: brightness, volume and media keys.
    case systemDefined
    case other
}

public struct InputEvent: Sendable {
    public var kind: InputEventKind
    public var keyCode: UInt16
    /// `kCGEventSourceUnixProcessID`. 0 for hardware, the poster's pid for synthetic events.
    public var sourcePID: Int64
    /// For `flagsChanged`: true when the modifier went down, false when it was released.
    public var modifierDown: Bool
    public var isRepeat: Bool
    public var timestamp: TimeInterval
    /// The event's raw flags. When present, `flagsChanged` direction is worked out per physical key from these
    /// and `modifierDown` is ignored.
    public var rawFlags: UInt64?

    public init(kind: InputEventKind, keyCode: UInt16 = 0, sourcePID: Int64, modifierDown: Bool = false,
                isRepeat: Bool = false, timestamp: TimeInterval = 0, rawFlags: UInt64? = nil) {
        self.kind = kind
        self.keyCode = keyCode
        self.sourcePID = sourcePID
        self.modifierDown = modifierDown
        self.isRepeat = isRepeat
        self.timestamp = timestamp
        self.rawFlags = rawFlags
    }
}

/// Works out whether a `flagsChanged` event is a press or a release of one physical key.
///
/// The aggregate flag (Command, Shift, ...) stays set while either side is held, so it cannot tell a release of
/// the left key from a press while the right one is down. The device-dependent bits name each side.
public struct ModifierTracker: Sendable {
    private struct Family {
        var aggregate: UInt64
        var sides: [UInt16: UInt64]
    }

    private static let families: [Family] = [
        Family(aggregate: 0x0010_0000, sides: [55: 0x08, 54: 0x10]),      // Command
        Family(aggregate: 0x0002_0000, sides: [56: 0x02, 60: 0x04]),      // Shift
        Family(aggregate: 0x0008_0000, sides: [58: 0x20, 61: 0x40]),      // Option
        Family(aggregate: 0x0004_0000, sides: [59: 0x01, 62: 0x2000]),    // Control
        Family(aggregate: 0x0001_0000, sides: [57: 0]),                   // Caps Lock
        Family(aggregate: 0x0080_0000, sides: [63: 0]),                   // Fn
    ]

    private var held: Set<UInt16> = []

    public init() {}

    /// True for a press, false for a release.
    public mutating func transition(keyCode: UInt16, rawFlags: UInt64) -> Bool {
        guard let family = Self.families.first(where: { $0.sides[keyCode] != nil }) else { return false }
        let side = family.sides[keyCode] ?? 0
        let sideBits = family.sides.values.reduce(0, |)
        let down: Bool
        if rawFlags & family.aggregate == 0 {
            // Nothing of this kind is held any more.
            for key in family.sides.keys { held.remove(key) }
            return false
        } else if side != 0, rawFlags & sideBits != 0 {
            down = rawFlags & side != 0
        } else {
            // No per-side bits on this event: the key changed, so it is the opposite of what it was.
            down = !held.contains(keyCode)
        }
        if down { held.insert(keyCode) } else { held.remove(keyCode) }
        return down
    }
}

public enum InputDecision: Equatable, Sendable {
    case pass
    case swallow
    /// The unlock key. Swallowed, then the session starts its reveal.
    case unlock
    /// The emergency sequence completed. Swallowed, then the session reveals without authentication.
    case emergency
}

/// Counts presses inside a sliding window: 8 Command presses within 4 seconds by default.
public struct CommandTapCounter: Sendable {
    public let required: Int
    public let window: TimeInterval
    private var presses: [TimeInterval] = []

    public init(required: Int = 8, window: TimeInterval = 4) {
        self.required = required
        self.window = window
    }

    /// True when this press completes the sequence. The counter then starts over.
    public mutating func register(at time: TimeInterval) -> Bool {
        presses.append(time)
        presses.removeAll { time - $0 > window }
        guard presses.count >= required else { return false }
        presses.removeAll()
        return true
    }

    public mutating func reset() { presses.removeAll() }
}

public struct InputPolicy: Sendable {
    public static let escapeKeyCode: UInt16 = 53
    public static let commandKeyCodes: Set<UInt16> = [54, 55]

    public enum Phase: Sendable {
        /// Physical input is blocked.
        case shielding
        /// Authentication was asked for but the system prompt is not up yet. Physical input stays blocked,
        /// so nothing typed in the meantime reaches the app behind the black host. Esc does nothing here:
        /// the reveal it would ask for is already under way.
        case awaitingPrompt
        /// The owner is typing a password or using Touch ID, so physical input must reach the system prompt.
        case authenticating
    }

    public var phase: Phase = .shielding
    public var unlockKeyCode: UInt16
    private var emergency: CommandTapCounter
    private var modifiers = ModifierTracker()

    public init(unlockKeyCode: UInt16 = InputPolicy.escapeKeyCode, emergency: CommandTapCounter = CommandTapCounter()) {
        self.unlockKeyCode = unlockKeyCode
        self.emergency = emergency
    }

    public mutating func decide(_ event: InputEvent) -> InputDecision {
        // Synthetic events come from agents driving the unlocked session and must arrive unchanged.
        if event.sourcePID > 0 { return .pass }

        var modifierDown = event.modifierDown
        if event.kind == .flagsChanged, let rawFlags = event.rawFlags {
            modifierDown = modifiers.transition(keyCode: event.keyCode, rawFlags: rawFlags)
        }
        if event.kind == .flagsChanged, Self.commandKeyCodes.contains(event.keyCode), modifierDown,
           emergency.register(at: event.timestamp) {
            return .emergency
        }
        // A modifier held while the veil came up, such as Control-Option from the shortcut itself, must be seen
        // going up. Otherwise the session keeps it pressed and every key an agent sends becomes a chord.
        if event.kind == .flagsChanged, !modifierDown { return .pass }
        if phase == .authenticating { return .pass }
        if phase == .awaitingPrompt { return .swallow }
        if event.kind == .keyDown, event.keyCode == unlockKeyCode, !event.isRepeat { return .unlock }
        return .swallow
    }
}

/// Hides the cursor once per armed session. `CGDisplayHideCursor` is reference counted system-wide, so hiding
/// once per display would need the same number of shows and leaves the cursor hidden when a display unplugs.
///
/// The lease only records a hide or a show after the caller reports that the system call worked.
public struct CursorLeaseCounter: Sendable {
    public private(set) var isHeld = false
    /// The pointer is shown for the authentication prompt while the session still holds the lease.
    public private(set) var isSuspended = false
    /// The session ended but the system refused the show, so one hide is still counted against DeskVeil.
    public private(set) var owesShow = false
    /// The last attempt to hide the pointer again after a prompt failed.
    public private(set) var rehideFailed = false
    private var reappearances = 0
    public private(set) var hideCalls = 0
    public private(set) var showCalls = 0

    public init() {}

    /// True when the pointer is hidden right now on DeskVeil's account.
    public var isHidden: Bool { (isHeld && !isSuspended) || owesShow }

    /// True when the pointer is visible although the session wants it hidden and no prompt is up.
    public var needsRehide: Bool { isHeld && isSuspended }

    /// True when the caller must hide the cursor now, then report the result with `confirmHide`.
    public mutating func acquire() -> Bool {
        guard !isHeld else { return false }
        isHeld = true
        isSuspended = false
        rehideFailed = false
        reappearances = 0
        if owesShow {
            // The hide of the session before is still in effect. It becomes this session's hide.
            owesShow = false
            return false
        }
        return true
    }

    /// A failed hide gives the lease back, so a later attempt hides again and no show is owed.
    public mutating func confirmHide(_ succeeded: Bool) {
        if succeeded {
            hideCalls += 1
        } else if isSuspended {
            // Still visible after a failed re-hide: stays suspended.
        } else {
            isHeld = false
        }
    }

    /// True when the caller must show the cursor for the prompt, then report with `confirmSuspend`.
    public mutating func suspend() -> Bool {
        guard isHeld, !isSuspended else { return false }
        isSuspended = true
        showCalls += 1
        return true
    }

    /// A failed show leaves the pointer hidden, and the lease says so.
    public mutating func confirmSuspend(_ shown: Bool) {
        guard isHeld, isSuspended, !shown else { return }
        isSuspended = false
        showCalls -= 1
    }

    /// What to do about the pointer while the prompt is up. Showing it is system-wide, but only the prompt's
    /// display needs it: anywhere else it would sit on a black cover.
    public enum PromptAction: Equatable, Sendable { case show, hide, none }

    public func promptAction(onPromptDisplay: Bool) -> PromptAction {
        guard isHeld, onPromptDisplay != isSuspended else { return .none }
        return onPromptDisplay ? .show : .hide
    }

    /// True when the caller must hide the cursor again after the prompt, then report with `confirmResume`.
    public mutating func resume() -> Bool {
        isHeld && isSuspended
    }

    /// A failed hide keeps the lease suspended, so `needsRehide` stays true and the caller tries again.
    public mutating func confirmResume(_ succeeded: Bool) {
        guard isHeld, isSuspended else { return }
        rehideFailed = !succeeded
        guard succeeded else { return }
        isSuspended = false
        hideCalls += 1
    }

    /// What WindowServer says about the pointer while it should be hidden. True when it is visible again and
    /// must be hidden again: `suspend` and show first, then hide, so the system still counts one hide.
    public mutating func mustRehide(seenVisible: Bool) -> Bool {
        guard isHeld, !isSuspended else { return false }
        reappearances = seenVisible ? reappearances + 1 : 0
        return seenVisible
    }

    /// True when hiding the pointer again has not helped on two passes in a row.
    public var staysVisible: Bool { isHeld && reappearances > 2 }

    /// True when the caller must show the cursor now, then report with `confirmRelease`. A suspended lease
    /// has already shown it.
    public mutating func release() -> Bool {
        guard isHeld else { return false }
        let hidden = !isSuspended
        isHeld = false
        isSuspended = false
        rehideFailed = false
        if hidden { showCalls += 1 }
        return hidden
    }

    /// A failed show is remembered as owed, so it is tried again instead of leaving the pointer hidden.
    public mutating func confirmRelease(_ shown: Bool) {
        guard !isHeld, !shown else { return }
        showCalls -= 1
        owesShow = true
    }

    /// The result of trying an owed show again.
    public mutating func confirmOwedShow(_ shown: Bool) {
        guard owesShow, shown else { return }
        owesShow = false
        showCalls += 1
    }
}
