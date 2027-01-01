import Foundation

/// Lets external monitors rest: after a while under the cover they go to DDC standby, where a backlight is off
/// and an OLED gets the idle time its maker asks for before it runs pixel maintenance.
public enum ExternalRest {
    /// Short breaks never reach this, so a monitor is not cycled every time its owner fetches a coffee.
    public static let delay: TimeInterval = 300

    /// Whether `plan` may be replaced by standby later in the session. Only the automatic choice is replaced; a
    /// mode the owner asked for by name stays. `excluded` holds monitors whose standby already failed or was
    /// rolled back in this session.
    public static func applies(to display: DisplaySnapshot, plan: DisplayPlan, request: ArmRequest,
                               ddc: Bool, excluded: Set<String>) -> Bool {
        // Standby can take a monitor off the display list. After a crash only its port still leads to it.
        ddc && display.route != nil && !display.isBuiltIn && display.kind != .virtual && !display.isAmbiguous
            && !excluded.contains(display.id)
            && (request.modeFor[display.id] ?? request.mode) == .auto
            && plan.target && (plan.mode == .overlay || plan.mode == .gamma) && !plan.zeroBrightness && !plan.ddcStandby
    }

    public static func isDue(veiledFor seconds: TimeInterval) -> Bool {
        seconds >= delay
    }

    public static func resting(_ plan: DisplayPlan) -> DisplayPlan {
        var plan = plan
        plan.mode = .ddcStandby
        plan.ddcStandby = true
        plan.optics = .standby
        return plan
    }

    /// The plan of a monitor that did not go to standby: what it ran before. A zero table stays planned.
    public static func abandoned(_ plan: DisplayPlan, kind: DisplayKind) -> DisplayPlan {
        var plan = plan
        plan.ddcStandby = false
        plan.mode = plan.zeroGamma ? .gamma : .overlay
        plan.optics = StrategyResolver.coverOptics(kind)
        return plan
    }
}

/// Watches one external backlight that was set to its minimum. A monitor can raise it again by itself, after an
/// input change or a menu timeout for example, and nothing tells the Mac.
public struct LuminanceHold: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Still at the minimum.
        case held
        /// It had been raised and was set back.
        case corrected
        /// It had been raised and the write to set it back failed.
        case correctionFailed
        case unanswered
        /// The session moved on before the check ran.
        case cancelled
    }

    public static let interval: TimeInterval = 60
    /// Some monitors never report 0. Writing to one for ever would wear its settings memory for nothing.
    public static let maximumCorrections = 3

    /// False once the backlight can no longer be claimed to be at its minimum.
    public private(set) var isConfirmed = true
    private var nextCheck: TimeInterval
    private var corrections = 0

    public init(sentAt now: TimeInterval) {
        nextCheck = now + Self.interval
    }

    /// The backlight was lowered again after a prompt. The corrections already used still count.
    public mutating func resumed(at now: TimeInterval) {
        nextCheck = now + Self.interval
        isConfirmed = corrections < Self.maximumCorrections
    }

    /// True when a check must be sent now. The next one is then an interval away.
    public mutating func beginCheck(at now: TimeInterval) -> Bool {
        guard now >= nextCheck, corrections < Self.maximumCorrections else { return false }
        nextCheck = now + Self.interval
        return true
    }

    /// Counted before the write goes out, so one whose result never arrives is not free.
    public mutating func beginCorrection() { corrections += 1 }

    /// The write was cancelled before it reached the monitor.
    public mutating func refundCorrection() { corrections = max(0, corrections - 1) }

    public mutating func record(_ outcome: Outcome) {
        switch outcome {
        case .held:
            isConfirmed = true
        case .corrected:
            isConfirmed = corrections < Self.maximumCorrections
        case .correctionFailed, .unanswered:
            isConfirmed = false
        case .cancelled:
            break
        }
    }
}
