import Foundation
import VeilCore

public enum ExitCode: Int, Codable, Sendable {
    case ok = 0
    case usage = 2
    case permissionNeeded = 3
    case unsupported = 4
    case authFailed = 5
    case degraded = 6
    case recoveryPending = 7
    case unavailable = 8
    case failure = 9
}

public enum VeilOperation: String, Codable, Sendable {
    case on, off, status, displays, doctor, probe, invalid
}

public enum Coverage: String, Codable, Sendable {
    case all, partial, none, unknown

    /// `protected` holds the displays that carry an installed cover, not the ones that were asked for.
    public static func assess(online: [String], protected: Set<String>) -> Coverage {
        guard !online.isEmpty else { return .unknown }
        let covered = online.filter(protected.contains).count
        return covered == online.count ? .all : (covered == 0 ? .none : .partial)
    }
}

public enum InputStatus: String, Codable, Sendable {
    case off, active, secure, degraded, unknown
}

public enum DisplayPhase: String, Codable, Sendable {
    case idle, `guard`, applying, verified, fault, missing, auth, restoring, pending
}

public enum CaptureResult: String, Codable, Sendable {
    case pass, fail, unknown
}

public enum RestoreStatus: String, Codable, Sendable {
    case clean, armed, pending, conflict
}

public enum CheckResult: String, Codable, Sendable {
    case pass, fail, unknown, blocked, na
}

public struct DisplayReport: Codable, Equatable, Sendable {
    public var id: String
    /// The monitor's model name. Serial numbers never appear in output.
    public var name: String
    public var kind: DisplayKind
    public var target: Bool
    public var online: Bool
    public var group: String?
    public var phase: DisplayPhase
    public var mode: AppliedMode
    public var optics: Optics
    public var capture: CaptureResult
    public var restore: RestoreStatus

    public init(id: String, name: String, kind: DisplayKind, target: Bool, online: Bool, group: String?,
                phase: DisplayPhase, mode: AppliedMode, optics: Optics, capture: CaptureResult, restore: RestoreStatus) {
        self.id = id
        self.name = name
        self.kind = kind
        self.target = target
        self.online = online
        self.group = group
        self.phase = phase
        self.mode = mode
        self.optics = optics
        self.capture = capture
        self.restore = restore
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind, forKey: .kind)
        try container.encode(target, forKey: .target)
        try container.encode(online, forKey: .online)
        // The schema requires the key to be present, with null for displays outside a mirror group.
        try container.encode(group, forKey: .group)
        try container.encode(phase, forKey: .phase)
        try container.encode(mode, forKey: .mode)
        try container.encode(optics, forKey: .optics)
        try container.encode(capture, forKey: .capture)
        try container.encode(restore, forKey: .restore)
    }
}

public struct Check: Codable, Equatable, Sendable {
    /// The display the check is about, or nil for a system-wide check.
    public var id: String?
    public var key: String
    public var result: CheckResult
    public var reason: String

    public init(id: String? = nil, key: String, result: CheckResult, reason: String) {
        self.id = id
        self.key = key
        self.result = result
        self.reason = reason
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(key, forKey: .key)
        try container.encode(result, forKey: .result)
        try container.encode(reason, forKey: .reason)
    }
}

/// The single envelope every command prints with `--json`, including failures.
public struct VeilResponse: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public var v: Int
    public var op: VeilOperation
    public var exit: ExitCode
    public var session: String?
    public var epoch: Int
    public var state: SessionState
    public var scope: String
    public var coverage: Coverage
    public var awake: Bool
    public var input: InputStatus
    public var ready: Bool
    public var displays: [DisplayReport]
    public var checks: [Check]
    /// One sentence for people. Automation reads the structured fields.
    public var message: String?

    public init(op: VeilOperation, exit: ExitCode = .ok, session: String? = nil, epoch: Int = 0,
                state: SessionState = .idle, scope: String = "none", coverage: Coverage = .none,
                awake: Bool = false, input: InputStatus = .off, ready: Bool = false,
                displays: [DisplayReport] = [], checks: [Check] = [], message: String? = nil) {
        v = Self.schemaVersion
        self.op = op
        self.exit = exit
        self.session = session
        self.epoch = epoch
        self.state = state
        self.scope = scope
        self.coverage = coverage
        self.awake = awake
        self.input = input
        self.ready = ready
        self.displays = displays
        self.checks = checks
        self.message = message
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(v, forKey: .v)
        try container.encode(op, forKey: .op)
        try container.encode(exit, forKey: .exit)
        try container.encode(session, forKey: .session)
        try container.encode(epoch, forKey: .epoch)
        try container.encode(state, forKey: .state)
        try container.encode(scope, forKey: .scope)
        try container.encode(coverage, forKey: .coverage)
        try container.encode(awake, forKey: .awake)
        try container.encode(input, forKey: .input)
        try container.encode(ready, forKey: .ready)
        try container.encode(displays, forKey: .displays)
        try container.encode(checks, forKey: .checks)
        try container.encodeIfPresent(message, forKey: .message)
    }

    public static func failure(_ op: VeilOperation, _ exit: ExitCode, _ message: String, state: SessionState = .idle) -> VeilResponse {
        VeilResponse(op: op, exit: exit, state: state, message: message)
    }

    public func jsonData(pretty: Bool = true) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return (try? encoder.encode(self)) ?? Data("{}".utf8)
    }
}

/// What the recovery journal says while no session of this process is armed.
public enum RecoveryState: Equatable, Sendable {
    case clean
    /// The journal belongs to a session that is running right now. Nothing is overdue.
    case activeSession
    case pending
    /// The journal exists but cannot be validated. It is kept, and treated as debt.
    case unreadable

    public var exit: ExitCode {
        switch self {
        case .clean, .activeSession: .ok
        case .pending, .unreadable: .recoveryPending
        }
    }

    public var sessionState: SessionState {
        switch self {
        case .clean, .activeSession: .idle
        case .pending, .unreadable: .pending
        }
    }

    public var check: Check {
        switch self {
        case .clean: Check(key: "recovery", result: .pass, reason: "clean")
        case .activeSession: Check(key: "recovery", result: .pass, reason: "held_by_running_session")
        case .pending: Check(key: "recovery", result: .fail, reason: "restores_pending")
        case .unreadable: Check(key: "recovery", result: .fail, reason: "journal_unreadable")
        }
    }

    public var message: String? {
        switch self {
        case .clean, .activeSession: nil
        case .pending: "Restores are pending. Run `desk-veil off` to apply them."
        case .unreadable: "The recovery journal cannot be read. It was left in place for inspection."
        }
    }
}

/// What one `desk-veil off` achieved. The answer is built from this when another session has started by the
/// time the last monitor reported back, so it never describes that other session.
public struct OffOutcome: Equatable, Sendable {
    /// The session the request ended, or nil when nothing was veiled.
    public var session: String?
    /// Restores that stayed owed apart from the monitor wakes this request is waiting for.
    public var otherDebt: Bool
    private var waiting: Set<String>
    private var failed = false

    public init(session: String?, wakes: Set<String>, otherDebt: Bool) {
        self.session = session
        waiting = wakes
        self.otherDebt = otherDebt
    }

    public mutating func wakeFinished(_ key: String, succeeded: Bool) {
        guard waiting.remove(key) != nil else { return }
        if !succeeded { failed = true }
    }

    public var isSettled: Bool { waiting.isEmpty }

    /// A wake that failed, or one that has not answered yet, is still owed.
    public var recovery: RecoveryState {
        otherDebt || failed || !waiting.isEmpty ? .pending : .clean
    }
}

extension VeilResponse {
    /// The envelope for a moment when nothing is veiled. Its exit code and state follow the recovery journal,
    /// so owed restores never look like success.
    public static func inactive(_ op: VeilOperation, recovery: RecoveryState, epoch: Int = 0,
                                displays: [DisplayReport] = [], checks: [Check] = []) -> VeilResponse {
        VeilResponse(op: op, exit: recovery.exit, epoch: epoch, state: recovery.sessionState,
                     displays: displays, checks: [recovery.check] + checks, message: recovery.message)
    }
}

/// Checks a response against schema v1 (`docs/schema/response.v1.schema.json`) and its semantic rules.
public enum ResponseValidator {
    private static let topLevel: Set<String> = [
        "v", "op", "exit", "session", "epoch", "state", "scope", "coverage", "awake", "input", "ready",
        "displays", "checks",
    ]
    private static let displayKeys: Set<String> = [
        "id", "name", "kind", "target", "online", "group", "phase", "mode", "optics", "capture", "restore",
    ]
    private static let checkKeys: Set<String> = ["id", "key", "result", "reason"]

    public static func isToken(_ text: String) -> Bool {
        guard let first = text.first, first.isASCII, first.isLowercase, text.count <= 64 else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || "_.-".contains($0)) }
    }

    /// An empty result means the document is valid.
    public static func violations(in data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ["not a JSON object"]
        }
        var problems: [String] = []
        for key in topLevel where object[key] == nil { problems.append("missing \(key)") }
        for key in object.keys where !topLevel.contains(key) && key != "message" { problems.append("unknown key \(key)") }
        if (object["v"] as? Int) != VeilResponse.schemaVersion { problems.append("v must be 1") }
        if let session = object["session"] as? String,
           !(session.count == 32 && HexText.isLowercaseHex(session)) {
            problems.append("session must be 32 lowercase hex digits")
        }
        if let scope = object["scope"] as? String,
           !["all", "builtin", "external", "none"].contains(scope), !VeilScope.isDisplayID(scope) {
            problems.append("scope \(scope)")
        }
        if let epoch = object["epoch"] as? Int, epoch < 0 { problems.append("epoch must not be negative") }
        // The key is optional, but when it is there it holds a sentence. The schema has no null for it.
        if let message = object["message"], !(message is String) { problems.append("message must be a string") }

        var ids: Set<String> = []
        let displays = object["displays"] as? [[String: Any]] ?? []
        for display in displays {
            for key in displayKeys where display[key] == nil { problems.append("display missing \(key)") }
            for key in display.keys where !displayKeys.contains(key) { problems.append("display unknown key \(key)") }
            if let id = display["id"] as? String {
                if !VeilScope.isDisplayID(id) { problems.append("display id \(id)") }
                if !ids.insert(id).inserted { problems.append("duplicate display id \(id)") }
            }
            if let group = display["group"], !(group is NSNull) {
                if let text = group as? String, VeilScope.isDisplayID(text) {} else { problems.append("display group \(group)") }
            }
        }
        if (object["displays"] as? [Any])?.count != displays.count { problems.append("displays must hold objects") }
        let checks = object["checks"] as? [[String: Any]] ?? []
        if (object["checks"] as? [Any])?.count != checks.count { problems.append("checks must hold objects") }
        for check in checks {
            for key in checkKeys where check[key] == nil { problems.append("check missing \(key)") }
            for key in check.keys where !checkKeys.contains(key) { problems.append("check unknown key \(key)") }
            if let id = check["id"], !(id is NSNull) {
                if let text = id as? String, VeilScope.isDisplayID(text) {} else { problems.append("check id \(id)") }
            }
            for field in ["key", "reason"] {
                if let text = check[field] as? String, !isToken(text) { problems.append("check \(field) \(text)") }
            }
        }
        // Enum membership is enforced by decoding into the typed model.
        guard let typed = try? JSONDecoder().decode(VeilResponse.self, from: data) else {
            problems.append("a field holds a value outside its enumeration")
            return problems
        }
        if typed.ready {
            if typed.state != .active || typed.scope != "all" || typed.coverage != .all || !typed.awake || typed.input != .active {
                problems.append("ready requires state=active, scope=all, coverage=all, awake and input=active")
            }
            if typed.displays.isEmpty { problems.append("ready with an empty display inventory") }
            for display in typed.displays {
                if display.restore == .pending || display.restore == .conflict {
                    problems.append("ready with an unresolved restore on \(display.id)")
                }
                if display.online, !display.target || display.capture == .fail || display.optics == .lit {
                    problems.append("ready with an unprotected display \(display.id)")
                }
            }
        }
        if typed.coverage == .all, typed.displays.isEmpty { problems.append("coverage=all with no displays") }
        return problems
    }
}
