import CoreGraphics
import Foundation
import VeilCore

/// A monitor that is owed a DDC power-on which the caller sends itself, off the main thread.
public struct DeferredWake: Equatable, Sendable {
    public var fingerprint: DisplayFingerprint
    public var cgID: UInt32?
    public var route: String?

    public init(fingerprint: DisplayFingerprint, cgID: UInt32?, route: String?) {
        self.fingerprint = fingerprint
        self.cgID = cgID
        self.route = route
    }
}

/// A monitor that is owed a DDC luminance restore which the caller sends itself, off the main thread.
public struct DeferredLuminance: Equatable, Sendable {
    public var fingerprint: DisplayFingerprint
    public var cgID: UInt32?
    public var route: String?
    public var value: UInt16

    public init(fingerprint: DisplayFingerprint, cgID: UInt32?, route: String?, value: UInt16) {
        self.fingerprint = fingerprint
        self.cgID = cgID
        self.route = route
        self.value = value
    }
}

public struct RestoreOutcome: Sendable {
    /// What is still owed. Nil means the journal file was removed.
    public var remaining: RecoveryJournal?
    public var restored: Int
    /// Values someone else changed while veiled. They were left as found.
    public var conflicts: Int
    public var failures: Int
    /// Values that stay owed because the system would not say whether their hardware is still there.
    public var inconclusive = 0
    public var deferredWakes: [DeferredWake] = []
    public var deferredLuminances: [DeferredLuminance] = []
    /// Another session or restorer took the journal over while this one worked. Nothing was written to it.
    public var superseded = false

    public var isClean: Bool { remaining == nil && failures == 0 && inconclusive == 0 && !superseded }
}

public enum DDCWakeMode: Sendable {
    /// Send the power-on here and wait for it. For the CLI and the watchdog, which have nothing else to do.
    case inline
    /// Leave the power-on in the journal and report it. For the menu bar app, whose main thread must not wait
    /// on a monitor.
    case deferred
}

/// Puts hardware back from the journal. The menu bar app, the watchdog and `desk-veil off` all run this one
/// path, so a crash is restored exactly like a normal reveal.
///
/// Several of them can run at once. Each checks before every write that the journal is still the one it read,
/// and the final save or delete only happens under the journal lock if that is still true.
public enum HardwareRestorer {
    /// The brightness and backlight value DeskVeil writes while veiled.
    static let ownedLevel: Float = 0

    public static func restore(paths: VeilPaths, ddc: DDCWakeMode) -> RestoreOutcome {
        let journal: RecoveryJournal?
        do {
            journal = try JournalStore(file: paths.recovery).load()
        } catch {
            // A journal that cannot be validated is kept for inspection. Replaying it could write garbage.
            return RestoreOutcome(remaining: nil, restored: 0, conflicts: 0, failures: 1)
        }
        guard let journal else { return RestoreOutcome(remaining: nil, restored: 0, conflicts: 0, failures: 0) }
        return restore(journal, paths: paths, ddc: ddc)
    }

    public static func restore(_ journal: RecoveryJournal, paths: VeilPaths, ddc: DDCWakeMode) -> RestoreOutcome {
        let store = JournalStore(file: paths.recovery)
        let inventory = DisplayInventory.reading(map: DisplayMapStore(file: paths.displayMap))
        guard let online = inventory.snapshots else {
            // Without a display list nothing can be attributed, and nothing is known to have left. The journal
            // stays exactly as it is.
            return RestoreOutcome(remaining: journal, restored: 0, conflicts: 0, failures: 1)
        }
        let expected = journal.ownership
        var outcome = RestoreOutcome(remaining: journal, restored: 0, conflicts: 0, failures: 0)
        var completed: [RestoreAction] = []

        for action in RecoveryPlanner.actions(for: journal, online: online) {
            guard store.isOwned(by: expected) else {
                outcome.superseded = true
                outcome.restored = completed.count
                return outcome
            }
            switch action {
            case .ddcWake(let cgID, let fingerprint, let route):
                switch ddc {
                case .deferred:
                    outcome.deferredWakes.append(DeferredWake(fingerprint: fingerprint, cgID: cgID, route: route))
                case .inline:
                    if wake(cgID: cgID, route: route) { completed.append(action) } else { outcome.failures += 1 }
                }

            case .ddcLuminance(let cgID, let fingerprint, let route, let value):
                switch ddc {
                case .deferred:
                    outcome.deferredLuminances.append(DeferredLuminance(fingerprint: fingerprint, cgID: cgID, route: route, value: value))
                case .inline:
                    if restoreLuminance(cgID: cgID, route: route, value: value) { completed.append(action) } else { outcome.failures += 1 }
                }

            case .gamma(let cgID, _, let table):
                if DisplayGamma.write(table, to: cgID) { completed.append(action) } else { outcome.failures += 1 }

            case .brightness(let cgID, _, let value):
                switch settle(current: DisplayBrightness.get(cgID), baseline: value, write: {
                    guard DisplayBrightness.set(cgID, to: value) else { return false }
                    return BrightnessRestoreVerification.confirmed(
                        baseline: value, readBack: DisplayBrightness.get(cgID), owned: ownedLevel
                    )
                }) {
                case .done: completed.append(action)
                case .conflict:
                    outcome.conflicts += 1
                    completed.append(action)
                case .failed: outcome.failures += 1
                }

            case .keyboard(let id, let value):
                let lookup = KeyboardBacklight.lookup()
                let verdict = KeyboardRestoreRule.decide(owed: KeyboardObligation(keyboardID: id, brightness: value), lookup: lookup.reading)
                guard verdict != .strikeOff else {
                    completed.append(action)
                    continue
                }
                guard verdict == .restore, let keyboard = lookup.keyboard else {
                    // The lookup failed, which is not the same as the keyboard being gone. The level stays owed.
                    outcome.inconclusive += 1
                    continue
                }
                switch settle(current: keyboard.brightness, baseline: value, write: { keyboard.set(value) }) {
                case .done: completed.append(action)
                case .conflict:
                    outcome.conflicts += 1
                    completed.append(action)
                case .failed: outcome.failures += 1
                }
            }
        }
        outcome.restored = completed.count

        var remaining = RecoveryPlanner.settle(journal, completed: completed, online: online)
        remaining.epoch = journal.epoch + 1
        let owed = remaining.hasObligations ? remaining : nil
        do {
            switch try store.settle(owed, expecting: expected) {
            // The copy as written carries the revision the next writer has to name.
            case .saved(let written): outcome.remaining = written
            case .cleared: outcome.remaining = nil
            case .superseded: outcome.superseded = true
            }
        } catch {
            // The file still holds the journal this restore started from.
            outcome.failures += 1
        }
        return outcome
    }

    private enum Settled { case done, conflict, failed }

    private static func settle(current: Float?, baseline: Float, write: () -> Bool) -> Settled {
        guard let current else { return write() ? .done : .failed }
        switch RestoreDecision.decide(current: current, owned: ownedLevel, baseline: baseline) {
        case .alreadyRestored: return .done
        case .conflict: return .conflict
        case .restore: return write() ? .done : .failed
        }
    }

    private static func wake(cgID: CGDirectDisplayID?, route: String?) -> Bool {
        // A monitor leaving standby can miss the first write.
        for attempt in 0..<3 {
            if attempt > 0 { usleep(250_000) }
            let endpoint = cgID.flatMap(DDCEndpoint.find(for:)) ?? route.flatMap(DDCEndpoint.find(route:))
            if let endpoint, endpoint.wake() { return true }
        }
        return false
    }

    private static func restoreLuminance(cgID: CGDirectDisplayID?, route: String?, value: UInt16) -> Bool {
        for attempt in 0..<3 {
            if attempt > 0 { usleep(250_000) }
            let endpoint = cgID.flatMap(DDCEndpoint.find(for:)) ?? route.flatMap(DDCEndpoint.find(route:))
            if let endpoint, endpoint.setLuminance(value) { return true }
        }
        return false
    }
}
