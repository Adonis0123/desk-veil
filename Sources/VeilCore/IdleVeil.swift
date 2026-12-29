import Foundation

/// Presets for automatically veiling after a period without physical keyboard or mouse input.
public enum IdleVeilTimeout: Int, Codable, CaseIterable, Equatable, Sendable {
    case off = 0
    case oneMinute = 60
    case twoMinutes = 120
    case threeMinutes = 180
    case fiveMinutes = 300
    case tenMinutes = 600
    case fifteenMinutes = 900
    case thirtyMinutes = 1800

    public var seconds: TimeInterval { TimeInterval(rawValue) }

    public var label: String {
        switch self {
        case .off: "Off"
        case .oneMinute: "1 min"
        case .twoMinutes: "2 min"
        case .threeMinutes: "3 min"
        case .fiveMinutes: "5 min"
        case .tenMinutes: "10 min"
        case .fifteenMinutes: "15 min"
        case .thirtyMinutes: "30 min"
        }
    }
}

/// How long a video or call may hold auto-veil back, counted from the last physical input. Without a limit, an
/// app that never lets go of its display-sleep assertion keeps a still picture lit all night.
public enum MediaPauseLimit: Int, Codable, CaseIterable, Equatable, Sendable {
    case thirtyMinutes = 1800
    case oneHour = 3600
    case twoHours = 7200
    case unlimited = 0

    public var seconds: TimeInterval? { self == .unlimited ? nil : TimeInterval(rawValue) }
}

public struct IdleVeilConfig: Codable, Equatable, Sendable {
    public var timeout: IdleVeilTimeout
    /// Pause auto-veil while browsers, video players, calls or presentations hold a display-sleep assertion.
    public var pauseDuringMedia: Bool
    public var mediaPauseLimit: MediaPauseLimit

    public init(timeout: IdleVeilTimeout = .off, pauseDuringMedia: Bool = true, mediaPauseLimit: MediaPauseLimit = .oneHour) {
        self.timeout = timeout
        self.pauseDuringMedia = pauseDuringMedia
        self.mediaPauseLimit = mediaPauseLimit
    }

    private enum CodingKeys: String, CodingKey { case timeout, pauseDuringMedia, mediaPauseLimit }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timeout = try container.decodeIfPresent(IdleVeilTimeout.self, forKey: .timeout) ?? .off
        pauseDuringMedia = try container.decodeIfPresent(Bool.self, forKey: .pauseDuringMedia) ?? true
        mediaPauseLimit = try container.decodeIfPresent(MediaPauseLimit.self, forKey: .mediaPauseLimit) ?? .oneHour
    }
}

public struct DisplaySleepAssertionHolder: Equatable, Sendable {
    public var processName: String
    public var pid: Int32
    public var assertionType: String
    public var level: Int

    public init(processName: String, pid: Int32, assertionType: String, level: Int) {
        self.processName = processName
        self.pid = pid
        self.assertionType = assertionType
        self.level = level
    }
}

public enum IdleVeilDecision: Equatable, Sendable {
    case disabled
    case waiting(remaining: TimeInterval)
    case paused(reason: String)
    case countdown(secondsLeft: Int)
    case trigger
}

/// Pure rules for deciding when DeskVeil should automatically veil after physical inactivity.
public enum IdleVeilPolicy {
    /// Final seconds during which a gentle corner HUD lets the user cancel with a physical move or key.
    public static let graceSeconds: TimeInterval = 5
    /// Minimum physical pointer travel (in points) required to count as deliberate input rather than desk vibration.
    public static let pointerJitterThreshold: Double = 5

    /// Keep-awake utilities, AI automation drivers and system daemons that do not indicate active video playback or a call.
    public static let ignoredKeepAwakeProcesses: Set<String> = [
        "DeskVeil", "caffeinate", "Amphetamine", "KeepingYouAwake", "Lungo", "cua-driver", "powerd", "WindowServer",
    ]

    public static let displaySleepAssertionTypes: Set<String> = [
        "PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion",
    ]

    public static func isSignificantPointerMove(dx: Double, dy: Double) -> Bool {
        (dx * dx + dy * dy) >= (pointerJitterThreshold * pointerJitterThreshold)
    }

    /// Returns the name of the first app holding an active display-sleep assertion (excluding DeskVeil and keep-awake tools).
    public static func activeMediaHolder(in holders: [DisplaySleepAssertionHolder], ownPID: Int32) -> String? {
        holders.first { holder in
            holder.pid != ownPID
                && holder.level > 0
                && displaySleepAssertionTypes.contains(holder.assertionType)
                && !ignoredKeepAwakeProcesses.contains(holder.processName)
        }?.processName
    }

    /// Idle seconds after which auto-veil fires, or nil while `mediaHolder` may hold it back for ever.
    public static func triggerThreshold(config: IdleVeilConfig, mediaHolder: String?) -> TimeInterval? {
        guard config.pauseDuringMedia, mediaHolder != nil else { return config.timeout.seconds }
        return config.mediaPauseLimit.seconds.map { max($0, config.timeout.seconds) }
    }

    public static func evaluate(
        config: IdleVeilConfig,
        idleSeconds: TimeInterval,
        isVeiled: Bool,
        isLocked: Bool,
        secureInput: Bool,
        mediaHolder: String?
    ) -> IdleVeilDecision {
        guard config.timeout != .off else { return .disabled }
        if isVeiled { return .paused(reason: "already_veiled") }
        if isLocked { return .paused(reason: "screen_locked") }
        if secureInput { return .paused(reason: "secure_input") }
        guard let threshold = triggerThreshold(config: config, mediaHolder: mediaHolder) else {
            return .paused(reason: "media_active")
        }

        let clampedIdle = max(0, idleSeconds)
        if clampedIdle >= threshold { return .trigger }
        let remaining = threshold - clampedIdle
        if remaining <= graceSeconds {
            return .countdown(secondsLeft: max(1, Int(ceil(remaining))))
        }
        if config.pauseDuringMedia, mediaHolder != nil { return .paused(reason: "media_active") }
        return .waiting(remaining: remaining)
    }

    /// Computes the shortest positive idle sleep timer (minutes) from macOS display and system sleep settings.
    public static func effectiveSleepMinutes(displaySleep: Int?, systemSleep: Int?) -> Int? {
        let positive = [displaySleep, systemSleep].compactMap { value -> Int? in
            guard let value, value > 0 else { return nil }
            return value
        }
        return positive.min()
    }

    /// Returns the macOS idle sleep timer (minutes) if it will sleep/lock before Auto-Veil can fire.
    public static func conflictingSleepMinutes(timeout: IdleVeilTimeout, effectiveSleepMinutes: Int?) -> Int? {
        guard timeout != .off, let mins = effectiveSleepMinutes, mins > 0, timeout.rawValue >= mins * 60 else {
            return nil
        }
        return mins
    }

    /// Picks the longest preset strictly shorter than the macOS idle sleep timer so Auto-Veil fires first.
    public static func recommendedShorterTimeout(forSleepMinutes minutes: Int) -> IdleVeilTimeout? {
        guard minutes > 0 else { return nil }
        let limit = minutes * 60
        return IdleVeilTimeout.allCases
            .filter { $0 != .off && $0.rawValue < limit }
            .max(by: { $0.rawValue < $1.rawValue })
    }

    /// How long to pause the passive input tap after observing physical activity, eliminating 120Hz mouse IPC wakeups.
    public static func tapCooldownSeconds(for timeout: IdleVeilTimeout) -> TimeInterval {
        guard timeout != .off else { return 0 }
        return min(10.0, max(3.0, timeout.seconds * 0.08))
    }

    /// Coarser timer interval while far from the countdown window; switches to 1s precision in the final 15 seconds.
    public static func pollIntervalSeconds(remaining: TimeInterval) -> TimeInterval {
        remaining <= 15 ? 1.0 : 5.0
    }

    /// Only query system power assertions near the trigger window or while the user is inspecting the panel.
    public static func shouldPollMediaAssertions(remaining: TimeInterval, panelVisible: Bool) -> Bool {
        panelVisible || remaining <= 15
    }

    /// Warns when macOS will sleep/lock the display before Auto-Veil can take over.
    public static func displaySleepWarning(timeout: IdleVeilTimeout, effectiveSleepMinutes: Int?) -> String? {
        guard let mins = conflictingSleepMinutes(timeout: timeout, effectiveSleepMinutes: effectiveSleepMinutes) else {
            return nil
        }
        return "macOS sleeps or locks after \(mins) min. Pick a shorter timeout so DeskVeil veils first."
    }
}
