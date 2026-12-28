import Foundation

public enum DDCPolicyError: Error, Equatable, Sendable {
    /// VCP 0xD6 = 5 powers the monitor off so hard that many models stop answering DDC and need a button press.
    case hardOffForbidden
    case unsupportedCode(UInt8)
    case valueOutOfRange(code: UInt8, value: UInt16)
}

public enum DDCPolicy {
    public static let luminance: UInt8 = 0x10
    public static let powerMode: UInt8 = 0xD6
    public static let powerOn: UInt16 = 1
    public static let powerStandby: UInt16 = 4
    public static let powerHardOff: UInt16 = 5
    /// Monitors ignore DDC for a while after waking. Readbacks before this has elapsed prove nothing.
    public static let postWakeCooldown: TimeInterval = 12

    public static func validateWrite(code: UInt8, value: UInt16) throws {
        switch code {
        case powerMode:
            if value == powerHardOff { throw DDCPolicyError.hardOffForbidden }
            guard value == powerOn || value == 2 || value == powerStandby else {
                throw DDCPolicyError.valueOutOfRange(code: code, value: value)
            }
        case luminance:
            guard value <= 100 else { throw DDCPolicyError.valueOutOfRange(code: code, value: value) }
        default:
            throw DDCPolicyError.unsupportedCode(code)
        }
    }

    /// Some monitors report standby as 2 after being sent 4.
    public static func isStandbyReadback(_ value: UInt16) -> Bool {
        value == 2 || value == powerStandby
    }

    /// Standby is only sent to a monitor that reports itself powered on. Anything else, including no answer,
    /// leaves the monitor alone, so a restore never wakes one DeskVeil did not put to sleep.
    public static func mayEnterStandby(from reply: DDCReply?) -> Bool {
        if case .value(let current, _) = reply { return current == powerOn }
        return false
    }

    /// Returns a positive, in-range luminance baseline that is safe to dim to 0 and restore later.
    /// Monitors already at 0, unsupported, unreadable or reporting out-of-range values are left untouched.
    public static func dimmableLuminance(from reply: DDCReply?) -> UInt16? {
        guard case .value(let current, let maximum) = reply else { return nil }
        guard current > 0, current <= 100 else { return nil }
        if maximum > 0, current > maximum { return nil }
        return current
    }

    public static func canVerify(now: TimeInterval, lastWake: TimeInterval?) -> Bool {
        guard let lastWake else { return true }
        return now - lastWake >= postWakeCooldown
    }
}

/// The order of power commands for one monitor.
///
/// Standby is requested, then sent a moment later from a background queue. A reveal in between must stop the
/// send, and a wake must go to every monitor the standby may have reached, and to no other.
public struct StandbyLane: Equatable, Sendable {
    public private(set) var generation = 0
    /// The standby bytes were handed to the bus, whether or not the write has returned yet.
    public private(set) var attempted = false
    public private(set) var inStandby = false

    public init() {}

    /// A ticket for one standby request. It is void once `cancelPending` runs.
    public mutating func request() -> Int {
        generation += 1
        return generation
    }

    public mutating func cancelPending() {
        generation += 1
    }

    public func maySend(ticket: Int) -> Bool {
        ticket == generation
    }

    /// Checked on the queue right before the bytes go out. The attempt is marked in the same step, so a
    /// reveal that arrives during the write still finds this monitor among those to wake.
    public mutating func beginSend(ticket: Int) -> Bool {
        guard ticket == generation else { return false }
        attempted = true
        return true
    }

    public mutating func didSend() {
        attempted = true
        inStandby = true
    }

    /// False for a monitor this process never tried to put into standby: it is left alone.
    public var needsWake: Bool { attempted || inStandby }

    public mutating func didWake() {
        attempted = false
        inStandby = false
    }
}

/// How far a standby has got for one display.
public enum StandbyPhase: Equatable, Sendable {
    /// The monitor is being asked whether it is on. Nothing is in the journal and nothing was sent.
    case preparing
    /// The standby is in the journal and on its way to the monitor.
    case sending
    case sent

    /// A wake is owed only once the standby is in the journal and may have reached the monitor. Waking a
    /// monitor that was only being prepared could power on one that was off to begin with.
    public var owesWake: Bool { self != .preparing }
}

/// What the session looks like at one moment, as far as standby is concerned.
public struct StandbyContext: Equatable, Sendable {
    public var session: String?
    public var epoch: Int
    public var supervised: Bool
    public var displays: [DisplaySnapshot]
    public var plans: [DisplayPlan]
    public var quarantined: Set<String>

    public init(session: String? = nil, epoch: Int = 0, supervised: Bool = false, displays: [DisplaySnapshot] = [],
                plans: [DisplayPlan] = [], quarantined: Set<String> = []) {
        self.session = session
        self.epoch = epoch
        self.supervised = supervised
        self.displays = displays
        self.plans = plans
        self.quarantined = quarantined
    }
}

/// The conditions a standby was requested under. They are checked again before the standby goes into the
/// journal and once more right before it goes to the monitor.
public struct StandbyGuard: Equatable, Sendable {
    public var session: String
    public var epoch: Int
    public var displayID: String
    public var route: String?

    public init(session: String, epoch: Int, displayID: String, route: String?) {
        self.session = session
        self.epoch = epoch
        self.displayID = displayID
        self.route = route
    }

    /// True only when it is still the same session and layout, a watchdog is alive, the display is still on
    /// the same port and its plan still asks for standby.
    public func permits(_ now: StandbyContext) -> Bool {
        guard now.session == session, now.epoch == epoch, now.supervised, !now.quarantined.contains(displayID),
              let display = now.displays.first(where: { $0.id == displayID }),
              !display.isAmbiguous, display.route == route,
              let plan = now.plans.first(where: { $0.displayID == displayID }) else { return false }
        return plan.target && plan.ddcStandby
    }
}

/// The conditions an external LCD DDC luminance dim was requested under. Checked before recording to the
/// recovery journal and again on the monitor's serial queue right before bytes hit the bus.
public struct LuminanceGuard: Equatable, Sendable {
    public var session: String
    public var epoch: Int
    public var displayID: String
    public var route: String?

    public init(session: String, epoch: Int, displayID: String, route: String?) {
        self.session = session
        self.epoch = epoch
        self.displayID = displayID
        self.route = route
    }

    public func permits(_ now: StandbyContext) -> Bool {
        guard now.session == session, now.epoch == epoch, now.supervised,
              let display = now.displays.first(where: { $0.id == displayID }),
              !display.isAmbiguous, display.kind == .lcd, display.route == route,
              let plan = now.plans.first(where: { $0.displayID == displayID }) else { return false }
        return plan.target && plan.mode == .overlay && !plan.ddcStandby
    }
}

public enum DDCReply: Equatable, Sendable {
    case value(current: UInt16, maximum: UInt16)
    case unsupported
}

/// DDC/CI packet framing for the Apple Silicon `IOAVService` I2C path (host address 0x51, display 0x6E).
public enum DDCFraming {
    public static let dataAddress: UInt32 = 0x51
    public static let replyLength = 12

    public static func readRequest(code: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, code, 0]
        packet[3] = 0x6E ^ 0x51 ^ packet[0] ^ packet[1] ^ packet[2]
        return packet
    }

    public static func writeRequest(code: UInt8, value: UInt16) throws -> [UInt8] {
        try DDCPolicy.validateWrite(code: code, value: value)
        var packet: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF), 0]
        packet[5] = 0x6E ^ 0x51 ^ packet[0] ^ packet[1] ^ packet[2] ^ packet[3] ^ packet[4]
        return packet
    }

    /// Nil for a malformed reply, a bad checksum or a reply to a different code.
    public static func parseReadReply(_ bytes: [UInt8], code: UInt8) -> DDCReply? {
        guard bytes.count >= 11, bytes[0] == 0x6E, bytes[1] == 0x88 || bytes[1] == 0x51,
              bytes[2] == 0x02, bytes[4] == code else { return nil }
        var checksum: UInt8 = 0x50 ^ 0x6E ^ 0x88
        for index in 2..<10 { checksum ^= bytes[index] }
        guard checksum == bytes[10] else { return nil }
        switch bytes[3] {
        case 0x00:
            return .value(
                current: UInt16(bytes[8]) << 8 | UInt16(bytes[9]),
                maximum: UInt16(bytes[6]) << 8 | UInt16(bytes[7])
            )
        case 0x01:
            return .unsupported
        default:
            return nil
        }
    }
}

/// The layout facts that must not change while a monitor is in standby. If macOS treats standby as an unplug,
/// windows rearrange, so the standby is rolled back as soon as the signature drifts.
public struct TopologySignature: Equatable, Sendable {
    public struct Entry: Hashable, Sendable {
        public var key: String
        public var bounds: DisplayRect
        public var isActive: Bool
        public var mirrorsCGID: UInt32?
    }

    public var entries: [Entry]

    public init(_ displays: [DisplaySnapshot]) {
        entries = displays
            .map { Entry(key: $0.fingerprint.key, bounds: $0.bounds, isActive: $0.isActive, mirrorsCGID: $0.mirrorsCGID) }
            .sorted { $0.key < $1.key }
    }

    public func drifted(from baseline: TopologySignature) -> Bool {
        self != baseline
    }
}
