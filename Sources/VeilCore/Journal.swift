import Foundation

public struct GammaTable: Codable, Equatable, Sendable {
    public static let maximumSamples = 4096

    public var red: [Float]
    public var green: [Float]
    public var blue: [Float]

    public init(red: [Float], green: [Float], blue: [Float]) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var isValid: Bool {
        let count = red.count
        guard count >= 2, count <= Self.maximumSamples, green.count == count, blue.count == count else { return false }
        return (red + green + blue).allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }
    }

    public var isAllZero: Bool {
        (red + green + blue).allSatisfy { $0 == 0 }
    }
}

/// What must be put back on one display. Every value is the state from before DeskVeil touched it.
public struct DisplayObligation: Codable, Equatable, Sendable {
    public var fingerprint: DisplayFingerprint
    public var name: String
    public var brightness: Float?
    public var gamma: GammaTable?
    /// The monitor was powered on when DeskVeil sent it to standby, so it is owed a power-on.
    public var ddcStandby: Bool
    /// Original DDC VCP 0x10 luminance (1...100) before DeskVeil dimmed an external LCD to 0.
    public var ddcLuminance: UInt16?
    /// The display was unreachable at the last restore attempt, so the debt carries over.
    public var pending: Bool
    /// The port the display was on when its baselines were taken. It tells identical monitors apart and still
    /// reaches a monitor that dropped off the display list while in standby.
    public var route: String?

    public init(fingerprint: DisplayFingerprint, name: String, brightness: Float? = nil, gamma: GammaTable? = nil,
                ddcStandby: Bool = false, ddcLuminance: UInt16? = nil, pending: Bool = false, route: String? = nil) {
        self.fingerprint = fingerprint
        self.name = name
        self.brightness = brightness
        self.gamma = gamma
        self.ddcStandby = ddcStandby
        self.ddcLuminance = ddcLuminance
        self.pending = pending
        self.route = route
    }

    public var isEmpty: Bool {
        brightness == nil && gamma == nil && !ddcStandby && ddcLuminance == nil
    }

    private func sharesModel(with display: DisplaySnapshot) -> Bool {
        fingerprint.vendor == display.fingerprint.vendor && fingerprint.model == display.fingerprint.model
            && fingerprint.serial == display.fingerprint.serial && fingerprint.builtIn == display.fingerprint.builtIn
    }

    /// True only when `display` is certainly the one these values were taken from. An identical monitor on
    /// another port, or one whose port is unknown, is not.
    public func belongs(to display: DisplaySnapshot) -> Bool {
        guard fingerprint == display.fingerprint, !display.isAmbiguous else { return false }
        if fingerprint.builtIn { return true }
        // Values taken while the port was unknown carry no evidence which of two identical monitors they came
        // from. Once a twin is known to exist they match neither, and stay owed.
        guard let route else { return !display.hasTwin }
        return display.route == route
    }

    /// True when the port these values were recorded on now holds a monitor that is not their owner. Anything
    /// sent to that port would reach the wrong monitor.
    public func portTakenByAnother(in online: [DisplaySnapshot]) -> Bool {
        guard let route, !fingerprint.builtIn else { return false }
        return online.contains { $0.route == route && !belongs(to: $0) }
    }

    /// The display these values belong to, or nil while it is away or cannot be told from a twin.
    public func owner(in online: [DisplaySnapshot]) -> DisplaySnapshot? {
        let matches = online.filter(belongs(to:))
        return matches.count == 1 ? matches[0] : nil
    }

    /// True when the monitor has really left: nothing of its model is connected, or its port is empty. A twin
    /// that cannot be attributed does not count as gone.
    public func hasDeparted(from online: [DisplaySnapshot]) -> Bool {
        let sameModel = online.filter(sharesModel(with:))
        if sameModel.isEmpty { return true }
        if let route, !fingerprint.builtIn { return !sameModel.contains { $0.route == route || $0.route == nil } }
        return false
    }
}

public struct KeyboardObligation: Codable, Equatable, Sendable {
    public var keyboardID: UInt64
    public var brightness: Float

    public init(keyboardID: UInt64, brightness: Float) {
        self.keyboardID = keyboardID
        self.brightness = brightness
    }
}

public enum JournalError: Error, Equatable, Sendable {
    case malformed(String)
    case unsupportedVersion(Int)
    /// A write carried an epoch older than the one on disk.
    case staleEpoch(onDisk: Int, attempted: Int)
    /// Another session still owes restores. It must be reconciled before a new one starts.
    case foreignSession(String)
    /// The encoded journal would exceed what the reader accepts.
    case tooLarge(bytes: Int)
    /// A replacement journal left out something the one on disk still owes.
    case droppedObligation(String)
    case lockUnavailable(Int32)
    /// The journal on disk is not the revision the writer last saw. `onDisk` is 0 when the file is gone.
    case staleRevision(onDisk: UInt64, expected: UInt64)
}

/// Which session wrote a journal, and which write it was. Every change to the file raises the revision, so a
/// writer or restorer that read an older copy is told apart from the one that read the current file.
public struct JournalOwnership: Equatable, Sendable {
    public var session: String
    public var revision: UInt64

    public init(session: String, revision: UInt64) {
        self.session = session
        self.revision = revision
    }
}

public struct RecoveryJournal: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumBytes = 1 << 20

    public var version: Int
    public var session: String
    public var epoch: Int
    /// Counts the writes to the file. `JournalStore` sets it under the journal lock; nothing else does.
    public var revision: UInt64
    /// The process that runs the session. A restorer outside that process leaves the journal alone while
    /// it lives.
    public var ownerPID: Int32
    public var keyboard: KeyboardObligation?
    public var displays: [DisplayObligation]

    public init(session: String, epoch: Int, ownerPID: Int32) {
        version = Self.currentVersion
        self.session = session
        self.epoch = epoch
        revision = 0
        self.ownerPID = ownerPID
        displays = []
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        session = try container.decode(String.self, forKey: .session)
        epoch = try container.decode(Int.self, forKey: .epoch)
        // Journals written before revisions existed read as revision 0.
        revision = try container.decodeIfPresent(UInt64.self, forKey: .revision) ?? 0
        ownerPID = try container.decode(Int32.self, forKey: .ownerPID)
        keyboard = try container.decodeIfPresent(KeyboardObligation.self, forKey: .keyboard)
        displays = try container.decode([DisplayObligation].self, forKey: .displays)
    }

    public static func newSessionID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    public var hasObligations: Bool {
        keyboard != nil || displays.contains { !$0.isEmpty }
    }

    public var ownership: JournalOwnership {
        JournalOwnership(session: session, revision: revision)
    }

    public func obligation(for display: DisplaySnapshot) -> DisplayObligation? {
        displays.first { $0.belongs(to: display) }
    }

    private mutating func withObligation(_ display: DisplaySnapshot, _ body: (inout DisplayObligation) -> Void) {
        // An ambiguous display gets no entry: nothing recorded for it could be restored safely.
        guard !display.isAmbiguous else { return }
        if let index = displays.firstIndex(where: { $0.belongs(to: display) }) {
            body(&displays[index])
        } else if !displays.contains(where: { $0.fingerprint == display.fingerprint }) {
            var obligation = DisplayObligation(fingerprint: display.fingerprint, name: display.name, route: display.route)
            body(&obligation)
            displays.append(obligation)
        }
        // Otherwise the same identity is owed values from another port. Those stay untouched and this display
        // gets no hardware changes until that debt is settled.
    }

    /// True when every restore `other` still owes is also listed here.
    public func carries(_ other: RecoveryJournal) -> Bool {
        if let keyboard = other.keyboard, self.keyboard != keyboard { return false }
        return other.displays.filter { !$0.isEmpty }.allSatisfy { owed in
            displays.contains { mine in
                mine.fingerprint == owed.fingerprint && mine.route == owed.route
                    && (owed.brightness == nil || mine.brightness == owed.brightness)
                    && (owed.gamma == nil || mine.gamma == owed.gamma)
                    && (!owed.ddcStandby || mine.ddcStandby)
                    && (owed.ddcLuminance == nil || mine.ddcLuminance == owed.ddcLuminance)
            }
        }
    }

    // Baselines are recorded once. A second `on`, or a reconcile after hotplug, reads values DeskVeil itself
    // already blackened, and storing those would make the restore put the display back to black.

    public mutating func recordBrightness(_ value: Float, for display: DisplaySnapshot) {
        withObligation(display) { if $0.brightness == nil { $0.brightness = value } }
    }

    public mutating func recordGamma(_ table: GammaTable, for display: DisplaySnapshot) {
        withObligation(display) { if $0.gamma == nil { $0.gamma = table } }
    }

    public mutating func recordStandby(for display: DisplaySnapshot) {
        withObligation(display) { $0.ddcStandby = true }
    }

    public mutating func clearStandby(fingerprint: DisplayFingerprint, route: String?) {
        for index in displays.indices where displays[index].fingerprint == fingerprint && displays[index].route == route {
            displays[index].ddcStandby = false
        }
        displays.removeAll(where: \.isEmpty)
    }

    public mutating func recordDDCLuminance(_ value: UInt16, for display: DisplaySnapshot) {
        withObligation(display) { if $0.ddcLuminance == nil { $0.ddcLuminance = value } }
    }

    public mutating func clearDDCLuminance(fingerprint: DisplayFingerprint, route: String?) {
        for index in displays.indices where displays[index].fingerprint == fingerprint && displays[index].route == route {
            displays[index].ddcLuminance = nil
        }
        displays.removeAll(where: \.isEmpty)
    }

    public mutating func recordKeyboard(id: UInt64, brightness: Float) {
        if keyboard == nil { keyboard = KeyboardObligation(keyboardID: id, brightness: brightness) }
    }

    public func validate() throws {
        guard version == Self.currentVersion else { throw JournalError.unsupportedVersion(version) }
        guard session.count == 32, HexText.isLowercaseHex(session) else {
            throw JournalError.malformed("session")
        }
        guard epoch >= 0 else { throw JournalError.malformed("epoch") }
        if let keyboard, !(keyboard.brightness.isFinite && (0...1).contains(keyboard.brightness)) {
            throw JournalError.malformed("keyboard.brightness")
        }
        for display in displays {
            if let brightness = display.brightness, !(brightness.isFinite && (0...1).contains(brightness)) {
                throw JournalError.malformed("display.brightness")
            }
            if let gamma = display.gamma, !gamma.isValid { throw JournalError.malformed("display.gamma") }
            if let luminance = display.ddcLuminance, luminance > 100 {
                throw JournalError.malformed("display.ddcLuminance")
            }
        }
    }

    public func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        // The reader refuses anything larger, so a bigger file would be a journal nobody can replay.
        guard data.count <= Self.maximumBytes else { throw JournalError.tooLarge(bytes: data.count) }
        return data
    }

    public var fitsOnDisk: Bool {
        (try? encoded()) != nil
    }

    public static func decode(_ data: Data) throws -> RecoveryJournal {
        guard data.count <= maximumBytes else { throw JournalError.malformed("size") }
        let journal: RecoveryJournal
        do {
            journal = try JSONDecoder().decode(RecoveryJournal.self, from: data)
        } catch {
            throw JournalError.malformed("json")
        }
        try journal.validate()
        return journal
    }
}

/// The recovery journal on disk.
///
/// The menu bar app, its watchdog and `desk-veil off` all use this file, possibly at once. Every read, write
/// and delete happens under an exclusive `flock` on `recovery.lock`, and the lock is only ever held for the
/// file operation itself, never while hardware is being changed.
public struct JournalStore: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    public var lockFile: URL {
        file.deletingLastPathComponent().appendingPathComponent("recovery.lock")
    }

    public enum Settlement: Equatable, Sendable {
        /// What is still owed, as it was written.
        case saved(RecoveryJournal)
        case cleared
        /// Another session or restorer changed the journal in the meantime. Nothing was written.
        case superseded
    }

    /// The lock file is never deleted: unlinking it would let two processes lock two different inodes.
    private func locked<T>(_ body: () throws -> T) throws -> T {
        try OwnerOnlyFile.ensureDirectory(file.deletingLastPathComponent())
        let descriptor = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw JournalError.lockUnavailable(errno) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw JournalError.lockUnavailable(errno) }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Nil only when there is no file. A file that cannot be read or validated throws, so no caller can take
    /// it for an empty journal and write over it.
    private func read() throws -> RecoveryJournal? {
        guard let data = try OwnerOnlyFile.read(file) else { return nil }
        return try RecoveryJournal.decode(data)
    }

    /// Writes `journal` as the next revision after `existing`. Call it with the lock held.
    private func write(_ journal: RecoveryJournal, after existing: RecoveryJournal?) throws -> RecoveryJournal {
        var next = journal
        next.revision = max(existing?.revision ?? 0, journal.revision) &+ 1
        try OwnerOnlyFile.write(try next.encoded(), to: file)
        return next
    }

    public func load() throws -> RecoveryJournal? {
        // Only a file that is really absent skips the lock, so a read-only command on a clean system creates
        // nothing. Every other answer, an unreadable directory included, goes through the throwing read.
        var info = stat()
        if lstat(file.path, &info) != 0, errno == ENOENT { return nil }
        return try locked { try read() }
    }

    /// Call before every hardware mutation the journal describes. `expected` is the copy the caller last saw
    /// on disk, or nil when it believes there is none. Returns the journal as written.
    @discardableResult
    public func save(_ journal: RecoveryJournal, expecting expected: JournalOwnership?) throws -> RecoveryJournal {
        _ = try journal.encoded()
        return try locked {
            let existing = try read()
            if let existing {
                if let expected {
                    guard existing.ownership == expected, existing.session == journal.session else {
                        throw JournalError.staleRevision(onDisk: existing.revision, expected: expected.revision)
                    }
                    guard journal.epoch >= existing.epoch else {
                        throw JournalError.staleEpoch(onDisk: existing.epoch, attempted: journal.epoch)
                    }
                } else if existing.session == journal.session {
                    throw JournalError.staleRevision(onDisk: existing.revision, expected: 0)
                } else if existing.hasObligations {
                    throw JournalError.foreignSession(existing.session)
                }
            } else if let expected {
                throw JournalError.staleRevision(onDisk: 0, expected: expected.revision)
            }
            return try write(journal, after: existing)
        }
    }

    /// Starts a new session's journal. Debt left by `stale` moves into it in the same rename that replaces the
    /// old file, so there is no moment at which the debt is recorded nowhere. Returns the journal as written.
    @discardableResult
    public func adopt(_ journal: RecoveryJournal, replacing stale: JournalOwnership?) throws -> RecoveryJournal {
        _ = try journal.encoded()
        return try locked {
            let existing = try read()
            if let existing, existing.hasObligations {
                guard existing.ownership == stale else { throw JournalError.foreignSession(existing.session) }
                guard journal.carries(existing) else { throw JournalError.droppedObligation(existing.session) }
            }
            return try write(journal, after: existing)
        }
    }

    /// Finishes a restore that started from the journal `expected` describes: writes what is still owed, or
    /// removes the file when nothing is. Does neither if the journal changed in the meantime.
    @discardableResult
    public func settle(_ remaining: RecoveryJournal?, expecting expected: JournalOwnership) throws -> Settlement {
        let owed = remaining.flatMap { $0.hasObligations ? $0 : nil }
        _ = try owed?.encoded()
        return try locked {
            guard let existing = try read(), existing.ownership == expected else { return .superseded }
            if let owed { return .saved(try write(owed, after: existing)) }
            try OwnerOnlyFile.remove(file)
            return .cleared
        }
    }

    /// Changes the journal `expected` describes and nothing else: a completion that arrives after the journal
    /// moved on changes nothing. The file is removed when the change settled the last obligation.
    @discardableResult
    public func amend(expecting expected: JournalOwnership, _ change: (inout RecoveryJournal) -> Void) throws -> Settlement {
        try locked {
            guard var journal = try read(), journal.ownership == expected else { return .superseded }
            let existing = journal
            change(&journal)
            guard journal.hasObligations else {
                try OwnerOnlyFile.remove(file)
                return .cleared
            }
            journal.epoch += 1
            return .saved(try write(journal, after: existing))
        }
    }

    public func isOwned(by expected: JournalOwnership) -> Bool {
        (try? load())?.ownership == expected
    }
}

/// The session's view of its journal. `committed` is always what is on disk.
///
/// Hardware may only be changed for values listed in `committed`. A change is published here after it has been
/// saved, so a failed save leaves both the file and the permission to write hardware as they were.
public struct JournalLedger: Sendable {
    public let store: JournalStore
    public private(set) var committed: RecoveryJournal?

    public init(store: JournalStore) {
        self.store = store
    }

    public mutating func open(_ journal: RecoveryJournal, replacing stale: JournalOwnership?) throws {
        committed = try store.adopt(journal, replacing: stale)
    }

    /// Saves a changed copy and publishes it. False when nothing was saved; `committed` is then unchanged.
    @discardableResult
    public mutating func commit(epoch: Int, _ change: (inout RecoveryJournal) -> Void) -> Bool {
        guard var candidate = committed else { return false }
        change(&candidate)
        candidate.epoch = max(candidate.epoch, epoch)
        guard candidate != committed, let seen = committed?.ownership else { return true }
        do {
            // The save names the revision this ledger last wrote. If anything else touched the file since,
            // it fails and nothing is published.
            committed = try store.save(candidate, expecting: seen)
        } catch {
            return false
        }
        return true
    }

    /// Forgets the journal without touching the file. The restorer settles the file.
    public mutating func close() {
        committed = nil
    }

    public func obligation(for display: DisplaySnapshot) -> DisplayObligation? {
        committed?.obligation(for: display)
    }

    public func permitsBrightness(on display: DisplaySnapshot) -> Bool {
        obligation(for: display)?.brightness != nil
    }

    public func permitsGamma(on display: DisplaySnapshot) -> Bool {
        obligation(for: display)?.gamma != nil
    }

    public func permitsStandby(on display: DisplaySnapshot) -> Bool {
        obligation(for: display)?.ddcStandby == true
    }

    public func permitsDDCLuminance(on display: DisplaySnapshot) -> Bool {
        obligation(for: display)?.ddcLuminance != nil
    }

    public func permitsKeyboard(id: UInt64) -> Bool {
        committed?.keyboard?.keyboardID == id
    }

    public var hasKeyboardObligation: Bool {
        committed?.keyboard != nil
    }
}

public enum RestoreAction: Equatable, Sendable {
    case brightness(cgID: UInt32, fingerprint: DisplayFingerprint, value: Float)
    case gamma(cgID: UInt32, fingerprint: DisplayFingerprint, table: GammaTable)
    /// `cgID` is nil when the monitor is off the display list and is reached through its port alone.
    case ddcWake(cgID: UInt32?, fingerprint: DisplayFingerprint, route: String?)
    case ddcLuminance(cgID: UInt32, fingerprint: DisplayFingerprint, route: String?, value: UInt16)
    case keyboard(id: UInt64, value: Float)
}

public enum RestoreDecision: Equatable, Sendable {
    case alreadyRestored
    case restore
    /// Something other than DeskVeil changed the value. It is left alone.
    case conflict

    /// `owned` is the value DeskVeil wrote, `baseline` the value from before.
    public static func decide(current: Float, owned: Float, baseline: Float, tolerance: Float = 0.01) -> RestoreDecision {
        // WHY: A baseline within the tolerance of the owned value would otherwise read as "already restored"
        // while the display still sits at exactly what DeskVeil wrote.
        if current == owned, baseline != owned { return .restore }
        if abs(current - baseline) <= tolerance { return .alreadyRestored }
        if abs(current - owned) <= tolerance { return .restore }
        return .conflict
    }
}

public enum RecoveryPlanner {
    /// Actions for displays that are connected now, in reverse order of mutation: DDC wake, gamma, brightness,
    /// then the keyboard. A display that cannot be attributed with certainty gets no action.
    public static func actions(for journal: RecoveryJournal, online: [DisplaySnapshot]) -> [RestoreAction] {
        var result: [RestoreAction] = []
        for obligation in journal.displays.reversed() {
            let display = obligation.owner(in: online)
            if obligation.ddcStandby, display != nil || Self.mayWakeByPort(obligation, online: online) {
                // Standby can drop a monitor from the display list. Its port still reaches it.
                result.append(.ddcWake(cgID: display?.cgID, fingerprint: obligation.fingerprint, route: obligation.route))
            }
            guard let display else { continue }
            if let luminance = obligation.ddcLuminance {
                result.append(.ddcLuminance(cgID: display.cgID, fingerprint: obligation.fingerprint, route: obligation.route, value: luminance))
            }
            if let gamma = obligation.gamma {
                result.append(.gamma(cgID: display.cgID, fingerprint: obligation.fingerprint, table: gamma))
            }
            if let brightness = obligation.brightness {
                result.append(.brightness(cgID: display.cgID, fingerprint: obligation.fingerprint, value: brightness))
            }
        }
        if let keyboard = journal.keyboard {
            result.append(.keyboard(id: keyboard.keyboardID, value: keyboard.brightness))
        }
        return result
    }

    /// True when a monitor that is off the display list may be woken through the port it was last on: it has
    /// really left the list, and no other monitor is seen on that port now.
    public static func mayWakeByPort(_ obligation: DisplayObligation, online: [DisplaySnapshot]) -> Bool {
        obligation.route != nil && obligation.hasDeparted(from: online) && !obligation.portTakenByAnother(in: online)
    }

    /// Actions for a display list that may have failed to load. A failed query yields none.
    public static func actions(for journal: RecoveryJournal, inventory: InventoryReading) -> [RestoreAction] {
        inventory.snapshots.map { actions(for: journal, online: $0) } ?? []
    }

    /// The journal after `completed` actions succeeded. Obligations for missing displays stay as pending debt.
    public static func settle(_ journal: RecoveryJournal, completed: [RestoreAction], online: [DisplaySnapshot]) -> RecoveryJournal {
        var next = journal
        func index(_ fingerprint: DisplayFingerprint) -> Int? {
            next.displays.firstIndex { $0.fingerprint == fingerprint }
        }
        for action in completed {
            switch action {
            case .keyboard:
                next.keyboard = nil
            case .brightness(_, let fingerprint, _):
                if let index = index(fingerprint) { next.displays[index].brightness = nil }
            case .gamma(_, let fingerprint, _):
                if let index = index(fingerprint) { next.displays[index].gamma = nil }
            case .ddcWake(_, let fingerprint, _):
                if let index = index(fingerprint) { next.displays[index].ddcStandby = false }
            case .ddcLuminance(_, let fingerprint, _, _):
                if let index = index(fingerprint) { next.displays[index].ddcLuminance = nil }
            }
        }
        for index in next.displays.indices where next.displays[index].owner(in: online) == nil {
            // WindowServer drops a custom transfer table when its display disconnects, so that debt is void.
            // A twin that is connected but cannot be attributed may still hold the table, so its debt stays.
            if next.displays[index].hasDeparted(from: online) { next.displays[index].gamma = nil }
            next.displays[index].pending = !next.displays[index].isEmpty
        }
        next.displays.removeAll(where: \.isEmpty)
        return next
    }

    /// As above, for a display list that may have failed to load. Without a list nothing is known to have left,
    /// so only the completed actions are struck off and every other obligation is kept as it is.
    public static func settle(_ journal: RecoveryJournal, completed: [RestoreAction], inventory: InventoryReading) -> RecoveryJournal {
        guard let online = inventory.snapshots else {
            var next = journal
            for case .keyboard in completed { next.keyboard = nil }
            return next
        }
        return settle(journal, completed: completed, online: online)
    }
}

/// What looking for the backlit keyboard found.
public enum KeyboardLookup: Equatable, Sendable {
    case found(id: UInt64, level: Double)
    /// The system answered, and it has no backlit keyboard.
    case noBacklightHardware
    /// The lookup itself failed. Nothing is known about the keyboard.
    case unavailable(String)
}

public enum KeyboardRestoreRule {
    public enum Verdict: Equatable, Sendable {
        case restore
        /// The keyboard the value belongs to is gone, so there is nothing to put back.
        case strikeOff
        /// Nothing was learned. The value stays owed.
        case keepPending
    }

    /// DeskVeil sets the stored backlight level to zero (F-06), so the saved level is the only record of the
    /// owner's setting. It is struck off only on a positive answer that its keyboard is gone.
    public static func decide(owed: KeyboardObligation, lookup: KeyboardLookup) -> Verdict {
        switch lookup {
        case .found(let id, _): id == owed.keyboardID ? .restore : .strikeOff
        case .noBacklightHardware: .strikeOff
        case .unavailable: .keepPending
        }
    }
}

/// Whether `desk-veil off` may restore from the journal on its own, without the menu bar app.
public enum StandaloneRestoreRule {
    public enum Verdict: Equatable, Sendable {
        /// No journal owed anything when checked; do not reload a journal created afterwards.
        case nothingToRestore
        /// Restore strictly this checked snapshot (and its ownership revision).
        case restore(RecoveryJournal)
        /// The app that owns the journal is alive but did not answer. Its session is still using the journal.
        case controllerAlive
    }

    /// `isLiveController` says whether a pid is a running DeskVeil app.
    public static func decide(journal: RecoveryJournal?, isLiveController: (Int32) -> Bool) -> Verdict {
        guard let journal else { return .nothingToRestore }
        if isLiveController(journal.ownerPID) { return .controllerAlive }
        return .restore(journal)
    }
}
