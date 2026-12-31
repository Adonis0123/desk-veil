import Foundation

public enum SessionState: String, Codable, Sendable {
    case idle
    case arming
    case active
    case reconciling
    case degraded
    case auth
    case restoring
    /// Restores are owed to a display that is not connected.
    case pending
    case unavailable
}

public enum RevealTrigger: Equatable, Sendable {
    /// Esc, the global shortcut or the menu. Honors `Require Touch ID to Unlock`.
    case owner
    /// 8x Command or `desk-veil off`. Never asks for authentication, so the owner cannot be locked out.
    case emergency
}

public enum SessionEvent: Equatable, Sendable {
    case arm(session: String, requireAuth: Bool, targets: Set<String>, isProbe: Bool = false)
    case armFinished(epoch: Int, inputShielded: Bool)
    case armFailed(epoch: Int)
    case topologyChanged(targets: Set<String>)
    case reconcileFinished(epoch: Int, inputShielded: Bool)
    case inputShieldChanged(shielded: Bool)
    case reveal(RevealTrigger)
    case authSucceeded
    case authFailed
    case restoreFinished(debtRemains: Bool)
    /// The journal was checked while no session ran: debt appeared, or the last of it was paid.
    case debtChanged(remains: Bool)
    /// A monitor reacted to standby as to an unplug. It gets the cover only for the rest of the session.
    case standbyQuarantined(String)
}

/// What to do with an `on` request, decided before anything else is touched.
public enum ArmAdmission: Equatable, Sendable {
    case start
    /// The running session already is what was asked for.
    case alreadyRunning
    /// A session runs with other settings. The reason is a token such as `scope_differs`.
    case incompatible(String)
    case busy
    /// A live probe owns the session and ends it on its own timer, so nothing may join it.
    case probeInProgress
}

/// Ties a delayed action to the session that scheduled it.
public struct SessionTicket: Equatable, Sendable {
    public let session: String
    public let armEpoch: Int
}

public enum SessionEffect: Equatable, Sendable {
    case beginArm(targets: Set<String>)
    case cover(Set<String>)
    case uncover(Set<String>)
    /// Displays that left while hardware changes were applied. Their restores stay in the journal.
    case recordDebt(Set<String>)
    case beginAuth
    case resumeShield
    case beginRestore
    case rejectedBusy
    case ignoredStale
}

/// The session reducer. It owns no timers, windows or hardware; the engine performs the effects it returns.
public struct SessionModel: Sendable {
    public private(set) var state: SessionState = .idle
    public private(set) var epoch = 0
    public private(set) var session: String?
    public private(set) var requireAuth = false
    public private(set) var covered: Set<String> = []
    /// True while the session belongs to `desk-veil probe --live`, which reveals it after two seconds.
    public private(set) var isProbe = false
    /// Displays, by `DisplaySnapshot.id`, that must not be sent to standby again in this session.
    public private(set) var quarantinedStandbyIDs: Set<String> = []
    public private(set) var isTerminating = false
    private var inputShielded = false
    private var armEpoch = 0

    public init() {}

    /// Marks the controller as quitting so queued arm or probe requests are refused during shutdown.
    public mutating func beginShutdown() {
        isTerminating = true
    }

    public var isArmed: Bool {
        switch state {
        case .arming, .active, .reconciling, .degraded, .auth: true
        case .idle, .restoring, .pending, .unavailable: false
        }
    }

    private var settledState: SessionState { inputShielded ? .active : .degraded }

    /// Nil when no session is armed.
    public func ticket() -> SessionTicket? {
        guard isArmed, let session else { return nil }
        return SessionTicket(session: session, armEpoch: armEpoch)
    }

    /// False once the session that issued `ticket` has ended, even if another one is armed now.
    public func honors(_ ticket: SessionTicket) -> Bool {
        isArmed && session == ticket.session && armEpoch == ticket.armEpoch
    }

    /// True when a callback that was queued by `origin`'s session may still act. A callback queued by a session
    /// that has ended is void, even if another session is armed by the time it runs.
    public func owns(callbackFrom origin: String?) -> Bool {
        guard let origin, isArmed else { return false }
        return session == origin
    }

    /// `running` is the request the current session was armed with. A request that leaves `requireAuth` unset
    /// asks for nothing in particular and matches either setting.
    public func admit(_ request: ArmRequest, running: ArmRequest) -> ArmAdmission {
        if isTerminating { return .busy }
        switch state {
        case .idle, .pending:
            return .start
        case .arming, .auth, .restoring, .unavailable:
            return .busy
        case .active, .degraded, .reconciling:
            // Answering "already running" here would hand the caller a veil that ends within two seconds.
            if isProbe { return .probeInProgress }
            if request.scope != running.scope { return .incompatible("scope_differs") }
            if request.mode != running.mode || request.modeFor != running.modeFor { return .incompatible("mode_differs") }
            if let wanted = request.requireAuth, wanted != requireAuth { return .incompatible("require_auth_differs") }
            return .alreadyRunning
        }
    }

    public mutating func handle(_ event: SessionEvent) -> [SessionEffect] {
        switch event {
        case .arm(let session, let requireAuth, let targets, let isProbe):
            if isTerminating { return [.rejectedBusy] }
            switch state {
            case .idle, .pending:
                self.session = session
                self.requireAuth = requireAuth
                self.isProbe = isProbe
                quarantinedStandbyIDs = []
                epoch += 1
                armEpoch = epoch
                covered = targets
                state = .arming
                return [.beginArm(targets: targets)]
            case .active, .degraded, .reconciling:
                // An equivalent `on` returns the running session and takes no new baselines.
                return []
            case .arming, .auth, .restoring, .unavailable:
                return [.rejectedBusy]
            }

        case .armFinished(let eventEpoch, let shielded):
            guard state == .arming, eventEpoch == epoch else { return [.ignoredStale] }
            inputShielded = shielded
            state = settledState
            return []

        case .armFailed(let eventEpoch):
            guard state == .arming, eventEpoch == epoch else { return [.ignoredStale] }
            state = .restoring
            return [.beginRestore]

        case .topologyChanged(let targets):
            guard isArmed else { return [] }
            let added = targets.subtracting(covered)
            let removed = covered.subtracting(targets)
            guard !added.isEmpty || !removed.isEmpty else { return [] }
            // Results computed against the old layout must not be applied to the new one.
            epoch += 1
            covered = targets
            if state == .active || state == .degraded { state = .reconciling }
            var effects: [SessionEffect] = []
            if !added.isEmpty { effects.append(.cover(added)) }
            if !removed.isEmpty {
                effects.append(.uncover(removed))
                effects.append(.recordDebt(removed))
            }
            return effects

        case .reconcileFinished(let eventEpoch, let shielded):
            guard state == .reconciling, eventEpoch == epoch else { return [.ignoredStale] }
            inputShielded = shielded
            state = settledState
            return []

        case .inputShieldChanged(let shielded):
            inputShielded = shielded
            if state == .active || state == .degraded { state = settledState }
            return []

        case .reveal(let trigger):
            switch state {
            case .active, .degraded, .reconciling, .arming:
                if requireAuth, trigger == .owner {
                    state = .auth
                    return [.beginAuth]
                }
                state = .restoring
                return [.beginRestore]
            case .auth:
                guard trigger == .emergency else { return [] }
                state = .restoring
                return [.beginRestore]
            case .idle, .restoring, .pending, .unavailable:
                return []
            }

        case .authSucceeded:
            guard state == .auth else { return [.ignoredStale] }
            state = .restoring
            return [.beginRestore]

        case .authFailed:
            guard state == .auth else { return [.ignoredStale] }
            state = settledState
            return [.resumeShield]

        case .restoreFinished(let debtRemains):
            guard state == .restoring else { return [.ignoredStale] }
            state = debtRemains ? .pending : .idle
            session = nil
            covered = []
            inputShielded = false
            isProbe = false
            quarantinedStandbyIDs = []
            return []

        case .standbyQuarantined(let id):
            guard isArmed else { return [.ignoredStale] }
            quarantinedStandbyIDs.insert(id)
            return []

        case .debtChanged(let remains):
            guard state == .idle || state == .pending else { return [.ignoredStale] }
            state = remains ? .pending : .idle
            return []
        }
    }
}

/// Whether the macOS GUI console session is currently unlocked and active on screen.
public enum SystemSessionState: String, Equatable, Sendable {
    case unlocked
    case screenLocked
    case offConsole
    case unknown

    public static func parse(screenLocked: Bool?, onConsole: Bool?) -> SystemSessionState {
        if screenLocked == true { return .screenLocked }
        if onConsole == false { return .offConsole }
        if screenLocked == false || onConsole == true { return .unlocked }
        return .unknown
    }

    public var isLocked: Bool {
        self == .screenLocked || self == .offConsole
    }

    public var reasonToken: String {
        switch self {
        case .unlocked: "unlocked"
        case .screenLocked: "screen_is_locked"
        case .offConsole: "off_console"
        case .unknown: "session_state_unavailable"
        }
    }
}

/// System-level lock or display-sleep events that invalidate an unlocked veil session.
public enum LockInterruptTrigger: Equatable, Sendable {
    case screenLocked
    case sessionResigned
    case screensSlept
    case sessionStateLocked
}

/// When the toggle shortcut may be unregistered for a moment, to check or change it.
public enum ShortcutCheckRule {
    /// Only between sessions. While one is armed or being restored, the shortcut is a way out.
    public static func permits(_ state: SessionState) -> Bool {
        switch state {
        case .idle, .pending: true
        case .arming, .active, .reconciling, .degraded, .auth, .restoring, .unavailable: false
        }
    }
}

/// Pure rules keeping DeskVeil from darkening or fighting the macOS Lock Screen.
public enum SessionLockRule {
    public static func blocksArm(state: SystemSessionState) -> Bool {
        state.isLocked
    }

    public static func shouldAutoReveal(isArmed: Bool, trigger _: LockInterruptTrigger) -> Bool {
        isArmed
    }
}

/// Verifies a non-zero display brightness restore did not stick at zero (e.g. while the panel slept or locked).
public enum BrightnessRestoreVerification {
    public static func confirmed(baseline: Float, readBack: Float?, owned: Float = 0) -> Bool {
        guard baseline > 0.02, let readBack else { return true }
        return readBack > owned + 0.004
    }
}
