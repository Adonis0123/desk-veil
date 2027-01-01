import AppKit
import CoreGraphics
import Foundation
import VeilCore
import VeilHardware
import VeilProtocol

/// Runs a veil session: covers, hardware backends, input shield, cursor, power assertions and recovery.
///
/// `SessionModel` decides what happens; this class performs it. The menu bar UI, the global shortcut and the
/// CLI socket all call the same entry points here.
///
/// Two rules hold everywhere in this file:
/// - Hardware is changed only for values `ledger` lists, and `ledger` lists only what is on disk.
/// - Nothing here waits on a monitor. DDC goes through `commander`, off the main thread.
@MainActor
public final class BlackoutEngine {
    public static let escapeHotkeyID: UInt32 = 2

    public var onChange: (() -> Void)?
    /// Read at arm time for requests that do not say whether to require authentication.
    public var configuration: () -> AppConfig = { AppConfig() }

    public let hotkeys = HotkeyMonitor()

    private struct StandbyRecord {
        var phase: StandbyPhase
        var target: DDCCommander.Target
        var fingerprint: DisplayFingerprint
        /// The layout from before the standby. A change means macOS took the standby for an unplug.
        var baseline: TopologySignature
        /// What had to hold when the standby was requested. Checked again before each later step.
        var conditions: StandbyGuard
        /// Tells a late answer for an earlier attempt from one for this attempt.
        var attempt: Int

        var wake: DeferredWake {
            DeferredWake(fingerprint: fingerprint, cgID: target.cgID, route: target.route)
        }
    }

    private struct LuminanceRecord {
        var phase: StandbyPhase
        var target: DDCCommander.Target
        var fingerprint: DisplayFingerprint
        var baseline: UInt16
        var conditions: LuminanceGuard
        var attempt: Int
        /// False when the journal already owed this backlight. That debt outlives a cancelled dim.
        var createdDebt = true

        var restore: DeferredLuminance {
            DeferredLuminance(fingerprint: fingerprint, cgID: target.cgID, route: target.route, value: baseline)
        }
    }

    private struct PendingProbe {
        var ticket: SessionTicket
        var timer: Timer
        var completion: @MainActor (VeilResponse) -> Void
    }

    private struct OffWaiter {
        var id: Int
        var outcome: OffOutcome
        var completion: @MainActor (VeilResponse) -> Void
    }

    private let paths: VeilPaths
    private let store: JournalStore
    private let mapStore: DisplayMapStore
    private let helper: URL?

    private var model = SessionModel()
    private var request = ArmRequest()
    private var displays: [DisplaySnapshot] = []
    private var plans: [DisplayPlan] = []
    private var ledger: JournalLedger
    private var capture: [String: CaptureResult] = [:]

    /// Why a display's backend is not in effect, by display ID.
    private var baselineFaults: [String: String] = [:]
    private var backendFaults: [String: String] = [:]
    private var standbyFaults: [String: String] = [:]
    /// Faults that belong to the session, not to one display, by check key.
    private var sessionFaults: [String: String] = [:]
    private var inventoryFailure: Int32?

    private let covers = CoverCoordinator()
    private let shield = InputShield()
    private let observer = DisplayObserver()
    private let power = PowerAssertions()
    private let auth = AuthGate()
    private let commander = DDCCommander()
    private var cursor = CursorLeaseCounter()
    private var cursorFault: String?
    private var keyboard: KeyboardBacklight?
    private var keyboardRetryAt: TimeInterval = 0
    private var watchdog: WatchdogLink?
    private var supervision = Supervision()
    /// The watchdog of a session that has ended while one of its monitors was still being woken. It is told
    /// to leave once every wake has succeeded. Until then it would still restore after a crash.
    private var retiringWatchdog: WatchdogLink?
    private var holdTimer: Timer?
    private var settleTimer: Timer?
    private var authSurface: AuthSurface?
    private var lastWake: TimeInterval?
    private var escapeFallback = false
    private var probe: PendingProbe?
    private var standby: [String: StandbyRecord] = [:]
    private var luminances: [String: LuminanceRecord] = [:]
    /// Displays that did not support DDC luminance dimming in this session, so we do not re-query them.
    private var luminanceSkipped: Set<String> = []
    private var luminanceHolds: [String: LuminanceHold] = [:]
    private var armedAt: TimeInterval = 0
    /// Displays with a DDC endpoint, as of the last layout.
    private var ddcCapable: Set<String> = []
    /// Displays whose standby failed in this session. They keep the cover and are not sent to rest again.
    private var restAbandoned: [String: String] = [:]
    private var ddcAttempts = 0
    private var luminanceRetryAt: [String: TimeInterval] = [:]
    private var captureProbes = 0
    /// Monitors this process sent to standby itself. For those the commander knows whether the standby really
    /// went out. Any other standby debt comes from an earlier run and is woken unconditionally.
    private var sentThisRun: Set<String> = []
    private var dimmedThisRun: Set<String> = []
    private var wakesInFlight: Set<String> = []
    private var luminanceRestoresInFlight: Set<String> = []
    private var wakeFailed = false
    private var luminanceRestoreFailed = false
    /// How to wake each monitor a standby of this run may have reached, by lane key.
    private var laneWakes: [String: DeferredWake] = [:]
    private var laneLuminances: [String: DeferredLuminance] = [:]
    /// The journal as the last restore left it on disk while no session runs. A wake that finishes later
    /// may only strike its debt from exactly that copy.
    private var idleDebt: JournalOwnership?
    private var offWaiters: [OffWaiter] = []
    private var nextWaiterID = 0
    private var authAttempt = 0
    private var authPreparation: AuthPreparation?
    private var authPreparationTimer: Timer?
    private var cursorRetryTimer: Timer?
    private var cursorRetries = 0
    private var lastPowerVerifyAt: TimeInterval = 0
    private var lastAutoRevealMessage: String?

    /// Why the toggle shortcut does not work, if so. The app delegate sets it; status reports it.
    public var toggleHotkeyFault: HotkeyStanding.Fault?

    /// False while the toggle shortcut must stay registered as it is.
    public var permitsShortcutCheck: Bool { ShortcutCheckRule.permits(model.state) }

    /// Display IDs that currently have an on-screen black cover window.
    public var coveredDisplayIDs: Set<CGDirectDisplayID> { covers.coveredIDs }

    public init(paths: VeilPaths, helper: URL?) {
        self.paths = paths
        store = JournalStore(file: paths.recovery)
        mapStore = DisplayMapStore(file: paths.displayMap)
        ledger = JournalLedger(store: store)
        self.helper = helper
        shield.onReveal = { [weak self] trigger, origin in self?.revealFromInput(trigger, origin: origin) }
        auth.onPromptActive = { [weak self] active in self?.promptActivityChanged(active) }
        auth.onTrack = { [weak self] in self?.syncPromptPointer() }
        observer.onTopologyChange = { [weak self] in self?.reconcile() }
        observer.onWake = { [weak self] in self?.woke() }
        observer.onSystemLock = { [weak self] trigger in self?.handleSystemLock(trigger) }
    }

    public var state: SessionState { model.state }
    public var isArmed: Bool { model.isArmed }
    public var isInputShielded: Bool { shield.isActive }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Starts watching displays and pays any debt a crashed session left behind.
    public func start() {
        observer.start()
        refreshDisplays()
        payDebtIfIdle()
    }

    // MARK: Inventory

    private func readInventory() -> InventoryReading {
        DisplayInventory.reading(overrides: configuration().kinds, map: mapStore, remember: true)
    }

    /// False when the system would not list the displays. `displays` then keeps its previous value: a failed
    /// query says nothing about what is connected, so no cover and no debt is dropped because of it.
    @discardableResult
    private func refreshDisplays() -> Bool {
        let reading = readInventory()
        displays = reading.resolved(keeping: displays)
        if case .failed(let code) = reading {
            inventoryFailure = code
            // `displays` may be out of date now, so darkening writes already queued are voided.
            publishContext()
            return false
        }
        inventoryFailure = nil
        return true
    }

    private func display(_ id: String) -> DisplaySnapshot? {
        displays.first { $0.id == id }
    }

    private static func laneKey(_ fingerprint: DisplayFingerprint, route: String?) -> String {
        "\(fingerprint.key)@\(route ?? "")"
    }

    // MARK: Arm

    @discardableResult
    public func arm(_ newRequest: ArmRequest = ArmRequest(), op: VeilOperation = .on) -> VeilResponse {
        arm(newRequest, op: op, isProbe: false)
    }

    private func arm(_ newRequest: ArmRequest, op: VeilOperation, isProbe: Bool) -> VeilResponse {
        if model.isTerminating {
            return .failure(op, .unavailable, "DeskVeil is quitting.", state: .unavailable)
        }
        let sessionState = SystemSession.current()
        if SessionLockRule.blocksArm(state: sessionState) {
            var response = VeilResponse.failure(
                op, .unavailable,
                "The Mac is locked. Unlock it first; DeskVeil only veils an unlocked session.",
                state: model.state
            )
            response.checks = [Check(key: "session.lock", result: .fail, reason: sessionState.reasonToken)]
            return response
        }
        lastAutoRevealMessage = nil
        // Decided first, before recovery debt or anything else is looked at. A session that is authenticating
        // or restoring must not have its journal reconciled from under it.
        switch model.admit(newRequest, running: request) {
        case .start:
            break
        case .busy:
            return .failure(op, .unavailable, "DeskVeil is busy. Try again in a moment.", state: model.state)
        case .alreadyRunning:
            return armResponse(op)
        case .probeInProgress:
            var response = status(op)
            response.exit = .unavailable
            response.ready = false
            response.checks.append(Check(key: "request", result: .fail, reason: "probe_in_progress"))
            response.message = "A live probe is running and ends by itself in a moment. Try again then."
            return response
        case .incompatible(let reason):
            var response = status(op)
            response.exit = .unavailable
            response.ready = false
            response.checks.append(Check(key: "request", result: .fail, reason: reason))
            response.message = "DeskVeil is already veiled with different settings. Run `desk-veil off`, then try again."
            return response
        }

        guard refreshDisplays() else {
            var response = VeilResponse.failure(op, .failure, "The display list could not be read, so nothing was changed.", state: model.state)
            response.checks = [Diagnostics.enumerationCheck(code: inventoryFailure ?? -1)]
            return response
        }
        let capabilities = DisplayInventory.capabilities(of: displays)
        let resolved: [DisplayPlan]
        do {
            resolved = try StrategyResolver.resolve(newRequest, displays: displays, capabilities: capabilities)
        } catch let error as StrategyError {
            return .failure(op, .unsupported, Self.describe(error), state: model.state)
        } catch {
            return .failure(op, .failure, "\(error)", state: model.state)
        }

        // Debt from an earlier session is paid first, so its baselines are never mistaken for this one's.
        // Whatever cannot be paid yet stays in the old file until the new journal replaces it in one write.
        var carried: RecoveryJournal?
        var owedWakes: [DeferredWake] = []
        var owedLuminances: [DeferredLuminance] = []
        do {
            if let stale = try store.load(), stale.hasObligations {
                let outcome = HardwareRestorer.restore(stale, paths: paths, ddc: .deferred)
                guard outcome.failures == 0, !outcome.superseded else {
                    refreshDebtState()
                    return .failure(op, .recoveryPending, "An earlier session could not be fully restored. Run `desk-veil off`.", state: .pending)
                }
                carried = outcome.remaining
                owedWakes = outcome.deferredWakes
                owedLuminances = outcome.deferredLuminances
            }
        } catch {
            refreshDebtState()
            return .failure(op, .recoveryPending, "The recovery journal cannot be read, so nothing was changed.", state: .pending)
        }

        let session = RecoveryJournal.newSessionID()
        let requireAuth = newRequest.requireAuth ?? configuration().requireAuth
        let targets = Set(resolved.filter(\.target).map(\.displayID))
        guard model.handle(.arm(session: session, requireAuth: requireAuth, targets: targets, isProbe: isProbe)) == [.beginArm(targets: targets)] else {
            return .failure(op, .unavailable, "DeskVeil is busy. Try again in a moment.", state: model.state)
        }
        request = newRequest
        plans = resolved
        resetSessionRecords()
        armedAt = now
        ddcCapable = Set(capabilities.filter(\.value.ddc).keys)

        // Covers go up before anything slower, so the screens are black at once. They change no hardware, so
        // they may precede the journal.
        syncCovers()
        power.hold()
        lastPowerVerifyAt = now

        // Supervision comes before the journal and before any hardware. Without a watchdog nobody would put
        // hardware back after a crash, so the session then runs on covers alone.
        retireWatchdog(force: true)
        startWatchdog()
        if !isSupervised {
            plans = StrategyResolver.coverOnly(plans, displays: displays, reason: "watchdog_unavailable")
        }

        var fresh = RecoveryJournal(session: session, epoch: model.epoch, ownerPID: getpid())
        fresh.displays = carried?.displays ?? []
        fresh.keyboard = carried?.keyboard
        do {
            try ledger.open(fresh, replacing: carried?.ownership)
            idleDebt = nil
        } catch {
            abortArm(debtRemains: carried != nil)
            return .failure(op, .failure, "The recovery journal could not be written, so nothing was changed.", state: model.state)
        }

        ensureBaselines()
        ensureKeyboard()
        publishContext()
        owedWakes.forEach { sendWake($0) }
        owedLuminances.forEach { sendLuminanceRestore($0) }
        hideCursor()
        shield.sessionID = session
        startInput()
        applyHardware()
        startHolding()

        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: shield.isActive))
        runCaptureProbe()
        onChange?()
        return armResponse(op)
    }

    private func resetSessionRecords() {
        capture = [:]
        baselineFaults = [:]
        backendFaults = [:]
        standbyFaults = [:]
        sessionFaults = [:]
        standby = [:]
        luminances = [:]
        luminanceSkipped = []
        luminanceHolds = [:]
        restAbandoned = [:]
        luminanceRetryAt = [:]
        cursorFault = nil
        keyboardRetryAt = 0
    }

    /// The keyboard backlight belongs to the built-in display. It is looked up when a built-in display is
    /// veiled with hardware control (never in cover-only `overlay` mode).
    private func ensureKeyboard() {
        guard keyboard == nil, isSupervised,
              plans.contains(where: { $0.target && $0.touchesHardware && display($0.displayID)?.isBuiltIn == true }) else { return }
        keyboard = KeyboardBacklight.lookup().keyboard
    }

    /// Undoes an arm that never got as far as changing hardware.
    private func abortArm(debtRemains: Bool) {
        covers.removeAll()
        power.release()
        watchdog?.finish()
        watchdog = nil
        supervision.ended()
        plans = []
        publishContext()
        _ = model.handle(.armFailed(epoch: model.epoch))
        _ = model.handle(.restoreFinished(debtRemains: debtRemains))
        onChange?()
    }

    private func armResponse(_ op: VeilOperation) -> VeilResponse {
        var response = status(op)
        if model.state == .degraded {
            response.exit = .degraded
            response.message = "Displays are veiled, but physical input is not blocked. Grant Accessibility to DeskVeil."
        }
        return response
    }

    private static func describe(_ error: StrategyError) -> String {
        switch error {
        case .emptyInventory: "No displays are connected."
        case .noTargets: "That selection matches no connected display."
        case .unknownDisplay(let id): "No connected display has the id \(id)."
        case .splitMirrorGroup: "That selection covers only part of a mirror group. Select every mirrored display."
        case .unsupported(let id, let mode): "Display \(id) does not support the \(mode.rawValue) mode."
        }
    }

    /// True while the watchdog process is alive. Nothing is darkened without it: no backlight, table, keyboard
    /// or standby write. Putting values back is always allowed.
    private var isSupervised: Bool { supervision.permitsHardware && watchdog?.isAlive == true }

    private func startWatchdog() {
        guard let helper, let link = WatchdogLink.start(helper: helper) else { return }
        link.onUnexpectedExit = { [weak self, weak link] in
            guard let self, let link, self.watchdog === link else { return }
            self.watchdogLost()
        }
        watchdog = link
        supervision.established()
    }

    /// The helper is gone. From here on a crash would leave hardware as it is, so nothing more is darkened:
    /// standbys that have not gone out are cancelled, and the hold timer stops writing until a new helper runs.
    private func watchdogLost() {
        guard supervision.lost(at: now) else { return }
        commander.cancelPending()
        for (id, record) in standby where !record.phase.owesWake { standby[id] = nil }
        for (id, record) in luminances where !record.phase.owesWake { luminances[id] = nil }
        publishContext()
        onChange?()
    }

    /// Notices a helper that died without its exit having been delivered yet, and tries a bounded number of
    /// times to start another.
    private func checkSupervision() {
        if supervision.isEstablished, watchdog?.isAlive != true { watchdogLost() }
        guard model.isArmed, supervision.shouldRetry(at: now) else { return }
        watchdog = nil
        startWatchdog()
        if isSupervised {
            publishContext()
            onChange?()
        }
    }

    /// Lets the watchdog of an ended session go. While one of that session's monitors is still owed a wake
    /// it stays, so the wake still happens if the app dies first. `force` is for a new session, which brings
    /// its own watchdog and carries the debt in its own journal.
    private var hasPendingDDCRestores: Bool {
        !wakesInFlight.isEmpty || !luminanceRestoresInFlight.isEmpty
    }

    private func retireWatchdog(force: Bool = false) {
        guard force || (!hasPendingDDCRestores && !wakeFailed && !luminanceRestoreFailed) else { return }
        retiringWatchdog?.finish()
        retiringWatchdog = nil
    }

    private var standbyContext: StandbyContext {
        StandbyContext(session: model.isArmed ? model.session : nil, epoch: model.epoch, supervised: isSupervised && inventoryFailure == nil,
                       displays: displays, plans: plans, quarantined: model.quarantinedStandbyIDs)
    }

    /// Hands the commander the present state, which it checks on a monitor's queue right before a standby.
    private func publishContext() {
        commander.publish(standbyContext)
    }

    /// Covers are per drawable surface: a mirror group is covered once, on its primary display. The surface
    /// under the authentication host has the host instead.
    private func syncCovers() {
        var expected = CoverageRule.expectedCovers(displays: displays, plans: plans)
        if let authSurface, auth.isHostVisible { expected.remove(authSurface.hostCGID) }
        covers.sync(expected)
    }

    // MARK: Journal and hardware

    /// Reads the baselines that targeted displays still lack and saves them. It runs at arm and after every
    /// display change, so a save that failed once is tried again.
    ///
    /// A baseline is only ever read here, and hardware is only changed once its baseline is in `ledger`. A
    /// display that already has one is skipped, so a value DeskVeil wrote is never read back as a baseline.
    private func ensureBaselines() {
        guard isSupervised, let committed = ledger.committed else { return }
        var candidate = committed
        var unreadable: [String: String] = [:]
        for plan in plans where plan.target && plan.touchesHardware {
            guard let display = display(plan.displayID), !display.isAmbiguous else { continue }
            if plan.zeroBrightness, candidate.obligation(for: display)?.brightness == nil {
                if let value = DisplayBrightness.get(display.cgID) {
                    candidate.recordBrightness(value, for: display)
                } else {
                    unreadable[display.id] = "brightness_unreadable"
                }
            }
            if plan.zeroGamma, candidate.obligation(for: display)?.gamma == nil {
                // Without a saved table there is nothing to restore from, so the table is left alone.
                if isAutomatic(display.id), let owed = candidate.obligation(for: display), owed.route == nil {
                    // The table would join an entry without a port, which a twin attached later could make unattributable.
                    unreadable[display.id] = "gamma_route_unknown"
                } else if let table = DisplayGamma.read(display.cgID), !table.isAllZero {
                    var larger = candidate
                    larger.recordGamma(table, for: display)
                    // The reader caps the journal at 1 MiB. A table that would push it over is not taken.
                    if larger.fitsOnDisk { candidate = larger } else { unreadable[display.id] = "gamma_table_too_large" }
                } else {
                    unreadable[display.id] = "gamma_unreadable"
                }
            }
        }
        baselineFaults = unreadable
        let saved = ledger.commit(epoch: model.epoch) { $0 = candidate }
        sessionFaults["journal"] = saved ? nil : "write_failed"
    }

    private func note(_ id: String, _ reason: String, failed: Bool) {
        if failed {
            backendFaults[id] = reason
        } else if backendFaults[id] == reason {
            backendFaults[id] = nil
        }
    }

    private func isLit(_ display: DisplaySnapshot) -> Bool {
        authSurface?.members.contains { $0.id == display.id } ?? false
    }

    /// Applies every backend whose baseline is on disk. Safe to repeat: it is also how WindowServer's reset of
    /// transfer tables after a reconfiguration is undone.
    private func applyHardware() {
        checkSupervision()
        guard isSupervised else { return }
        for plan in plans where plan.target {
            // The display behind the authentication prompt stays lit until the prompt is answered.
            guard let display = display(plan.displayID), !isLit(display) else { continue }
            checkSupervision()
            guard isSupervised else { return }
            if plan.zeroBrightness, ledger.permitsBrightness(on: display) {
                note(display.id, "brightness_write_failed", failed: !DisplayBrightness.set(display.cgID, to: 0))
            }
            // With a stale display list the ID may belong to another monitor by now.
            if plan.zeroGamma, inventoryFailure == nil, let saved = ledger.obligation(for: display)?.gamma {
                note(display.id, "gamma_write_failed", failed: !DisplayGamma.writeZero(to: display.cgID, samples: saved.red.count))
            }
            if plan.ddcStandby, standby[display.id] == nil { enterStandby(display) }
            dimIfPlanned(display, plan)
        }
    }

    // MARK: External rest

    /// Whether this display goes to standby later in the session, as far as is known now.
    private func willRest(_ display: DisplaySnapshot, _ plan: DisplayPlan) -> Bool {
        configuration().restExternalDisplays && isSupervised
            && ExternalRest.applies(to: display, plan: plan, request: request, ddc: ddcCapable.contains(display.id),
                                    excluded: model.quarantinedStandbyIDs.union(restAbandoned.keys))
    }

    /// Turns the covers of external monitors into standby once the veil has lasted long enough. Only the plan
    /// changes here; the hold loop then takes the same journaled path as `--mode ddc-standby`.
    private func beginRestIfDue() {
        guard inventoryFailure == nil, ExternalRest.isDue(veiledFor: now - armedAt) else { return }
        var changed = false
        for index in plans.indices {
            guard let display = display(plans[index].displayID), willRest(display, plans[index]),
                  settledLuminance(display) else { continue }
            plans[index] = ExternalRest.resting(plans[index])
            changed = true
        }
        guard changed else { return }
        publishContext()
        onChange?()
    }

    /// A dimmed monitor is never put to standby: it ignores DDC for a while after waking (F-14), so its saved
    /// backlight level could not be written back at the reveal.
    private func owesLuminance(_ display: DisplaySnapshot) -> Bool {
        luminances[display.id] != nil || ledger.obligation(for: display)?.ddcLuminance != nil
    }

    /// True when no backlight is owed. A level left over from an earlier session, on a monitor that was away when
    /// this one began, is written back first, at most once per cooldown.
    private func settledLuminance(_ display: DisplaySnapshot) -> Bool {
        guard owesLuminance(display) else { return true }
        if luminances[display.id] == nil, now >= luminanceRetryAt[display.id] ?? 0,
           let owed = ledger.obligation(for: display), let value = owed.ddcLuminance {
            luminanceRetryAt[display.id] = now + DDCPolicy.postWakeCooldown
            sendLuminanceRestore(DeferredLuminance(fingerprint: owed.fingerprint, cgID: display.cgID, route: owed.route, value: value))
        }
        return false
    }

    private func isAutomatic(_ id: String) -> Bool {
        (request.modeFor[id] ?? request.mode) == .auto
    }

    private func nextAttempt() -> Int {
        ddcAttempts += 1
        return ddcAttempts
    }

    // MARK: DDC standby

    /// Step one of three: ask the monitor whether it is on. Nothing is recorded or sent yet.
    private func enterStandby(_ display: DisplaySnapshot) {
        guard isSupervised, let ticket = model.ticket(), !model.quarantinedStandbyIDs.contains(display.id) else { return }
        guard DDCPolicy.canVerify(now: now, lastWake: lastWake) else {
            // The hold timer tries again once the monitor has settled after its last wake (F-14).
            standbyFaults[display.id] = "ddc_wake_cooldown"
            return
        }
        guard !isAutomatic(display.id) || display.route != nil else {
            // The port can go missing after the plan was made. Without it nobody could wake the monitor later.
            return abandonStandby(display.id, reason: "ddc_route_unknown")
        }
        if let owed = ledger.obligation(for: display) {
            guard !owed.ddcStandby else {
                // An earlier standby is settled before the next one, so its debt is never mistaken for the new one's.
                standbyFaults[display.id] = "ddc_wake_owed"
                sendWake(DeferredWake(fingerprint: owed.fingerprint, cgID: display.cgID, route: owed.route))
                return
            }
            guard !isAutomatic(display.id) || owed.route != nil else {
                // The standby would be recorded in this entry, and an entry without a port wakes nobody after a crash.
                return abandonStandby(display.id, reason: "ddc_route_unknown")
            }
        }
        guard settledLuminance(display) else {
            standbyFaults[display.id] = "ddc_luminance_owed"
            return
        }
        standbyFaults[display.id] = nil
        let target = DDCCommander.Target(key: Self.laneKey(display.fingerprint, route: display.route), cgID: display.cgID, route: display.route)
        let conditions = StandbyGuard(session: ticket.session, epoch: model.epoch, displayID: display.id, route: display.route)
        guard conditions.permits(standbyContext) else { return }
        standby[display.id] = StandbyRecord(phase: .preparing, target: target, fingerprint: display.fingerprint,
                                            baseline: TopologySignature(displays), conditions: conditions, attempt: nextAttempt())
        let id = display.id
        let attempt = ddcAttempts
        commander.prepareStandby(target) { [weak self] readiness in
            guard self?.standby[id]?.attempt == attempt else { return }
            self?.standbyPrepared(id, readiness: readiness, ticket: ticket)
        }
    }

    /// Step two: the monitor is on, so the standby goes into the journal. Only then is it sent.
    private func standbyPrepared(_ id: String, readiness: DDCCommander.Readiness, ticket: SessionTicket) {
        guard model.honors(ticket), let record = standby[id], record.phase == .preparing else { return }
        switch readiness {
        case .ready(let laneTicket):
            // The answer took a while. The standby is only recorded if the session, the layout, the port, the
            // plan and the watchdog are all still what they were when it was asked for.
            guard record.conditions.permits(standbyContext) else {
                commander.cancelPending(key: record.target.key)
                standby[id] = nil
                break
            }
            guard let display = display(id), !owesLuminance(display),
                  ledger.commit(epoch: model.epoch, { $0.recordStandby(for: display) }),
                  ledger.permitsStandby(on: display) else {
                commander.cancelPending(key: record.target.key)
                abandonStandby(id, reason: "journal_write_failed")
                return
            }
            standby[id]?.phase = .sending
            sentThisRun.insert(record.target.key)
            laneWakes[record.target.key] = record.wake
            publishContext()
            commander.sendStandby(record.target, ticket: laneTicket, guard: record.conditions) { [weak self] outcome in
                guard self?.standby[id]?.attempt == record.attempt else { return }
                self?.standbySent(id, outcome: outcome, ticket: ticket)
            }
        case .cancelled:
            standby[id] = nil
        case .notPoweredOn:
            // Not on, or no answer: left alone, so a later restore never wakes a monitor DeskVeil did not
            // put to sleep.
            abandonStandby(id, reason: "ddc_power_state_unknown")
        case .noEndpoint:
            abandonStandby(id, reason: "ddc_no_endpoint")
        }
        onChange?()
    }

    /// Step three: the result of the write.
    private func standbySent(_ id: String, outcome: DDCCommander.StandbyOutcome, ticket: SessionTicket) {
        // After a reveal the restore owns this monitor. Its wake is queued behind this write on the same queue.
        guard model.honors(ticket), let record = standby[id] else { return }
        switch outcome {
        case .sent:
            standby[id]?.phase = .sent
            // What was captured under the cover alone proves nothing about a monitor in standby.
            capture[id] = nil
            runCaptureProbe()
        case .cancelled:
            // The conditions no longer held on the queue, so no byte went out and nothing is owed.
            standby[id] = nil
            ledger.commit(epoch: model.epoch) { $0.clearStandby(fingerprint: record.fingerprint, route: record.target.route) }
        case .failed:
            // The write reported an error, which does not prove the monitor ignored it. The debt stays until
            // the wake below has gone through.
            abandonStandby(id, reason: "ddc_write_failed")
            sendWake(record.wake)
        }
        onChange?()
    }

    /// Gives up on standby for one display. Its black cover stays, and the report says so.
    private func abandonStandby(_ id: String, reason: String) {
        standby[id] = nil
        restAbandoned[id] = reason
        // Nobody asked for this standby by name, so a monitor that turned it down untouched is not at fault. One
        // that still owes a wake is.
        let owesWake = display(id).flatMap { ledger.obligation(for: $0)?.ddcStandby } ?? false
        standbyFaults[id] = isAutomatic(id) && !owesWake ? nil : reason
        if let index = plans.firstIndex(where: { $0.displayID == id }) {
            plans[index] = ExternalRest.abandoned(plans[index], kind: display(id)?.kind ?? .unknown)
        }
        publishContext()
    }

    /// If macOS reacts to standby as to an unplug, windows rearrange. The standby is undone at the first sign,
    /// and the monitor is kept out of standby for the rest of the session: its plan is forgotten when it drops
    /// off the display list, and without the quarantine it would be sent to standby again when it returns.
    private func rollBackStandbyIfDrifted() {
        guard !standby.isEmpty else { return }
        let current = TopologySignature(displays)
        for (id, record) in standby where record.phase.owesWake && current.drifted(from: record.baseline) {
            commander.cancelPending(key: record.target.key)
            _ = model.handle(.standbyQuarantined(id))
            abandonStandby(id, reason: "ddc_rolled_back_topology_drift")
            // The monitor may be off the display list by now. The commander still holds the endpoint it used
            // for the standby, and the debt stays in the journal until the wake has succeeded.
            sendWake(DeferredWake(fingerprint: record.fingerprint, cgID: display(id)?.cgID, route: record.target.route))
        }
    }

    /// Standbys whose display is no longer asked to be in standby: it left the scope, changed port or lost its
    /// plan while staying connected. One that was only being prepared is dropped. One that may have gone out
    /// is woken.
    private func withdrawUnplannedStandbys() {
        let context = standbyContext
        for (id, record) in standby {
            let planned = plans.contains { $0.displayID == id && $0.target && $0.ddcStandby }
            if record.phase == .preparing, !record.conditions.permits(context) {
                commander.cancelPending(key: record.target.key)
                standby[id] = nil
            } else if record.phase.owesWake, !planned, let display = display(id) {
                commander.cancelPending(key: record.target.key)
                standby[id] = nil
                sendWake(DeferredWake(fingerprint: record.fingerprint, cgID: display.cgID, route: record.target.route))
            }
        }
    }

    /// False when another monitor sits on the port, so no wake will be sent.
    @discardableResult
    private func sendWake(_ wake: DeferredWake) -> Bool {
        let key = Self.laneKey(wake.fingerprint, route: wake.route)
        // A wake goes out through the monitor's port. If the display list shows another monitor on that port
        // now, the wake would reach that one and the debt would be struck off for a monitor nobody woke.
        let owed = DisplayObligation(fingerprint: wake.fingerprint, name: "", ddcStandby: true, route: wake.route)
        if inventoryFailure == nil, owed.owner(in: displays) == nil, owed.portTakenByAnother(in: displays) { return false }
        guard wakesInFlight.insert(key).inserted else { return true }
        lastWake = now
        let target = DDCCommander.Target(key: key, cgID: wake.cgID, route: wake.route)
        // Forced only for debt from an earlier run, which is in the journal. For a monitor of this run the
        // commander knows whether a standby may have reached it, and leaves it alone otherwise.
        commander.wake(target, force: !sentThisRun.contains(key)) { [weak self] outcome in
            self?.wakeFinished(wake, key: key, outcome: outcome)
        }
        return true
    }

    private func wakeFinished(_ wake: DeferredWake, key: String, outcome: DDCCommander.WakeOutcome) {
        wakesInFlight.remove(key)
        lastWake = now
        let succeeded = outcome != .failed
        var othersOwed = false
        if succeeded {
            sentThisRun.remove(key)
            laneWakes[key] = nil
            if let display = displays.first(where: { $0.fingerprint == wake.fingerprint && $0.route == wake.route }),
               isAutomatic(display.id), standby[display.id] == nil {
                // Nobody asked for the standby by name, and it is undone: what the display runs now is in effect.
                standbyFaults[display.id] = nil
            }
            // The debt is struck off only now that the monitor has been woken.
            if ledger.committed != nil {
                ledger.commit(epoch: model.epoch) { $0.clearStandby(fingerprint: wake.fingerprint, route: wake.route) }
            } else if let expected = idleDebt {
                // No session runs. Only the journal the last restore left is changed, and only if it is
                // still that copy: a journal that moved on is left to whoever moved it.
                switch try? store.amend(expecting: expected, { $0.clearStandby(fingerprint: wake.fingerprint, route: wake.route) }) {
                case .saved(let written):
                    idleDebt = written.ownership
                    othersOwed = true
                case .cleared: idleDebt = nil
                case .superseded, nil: break
                }
            }
        } else {
            wakeFailed = true
        }
        if authPreparation != nil {
            authPreparation?.wakeFinished(key, succeeded: succeeded)
            continueAuth(authAttempt)
        }
        // A table that could not be written back during standby is tried again now. Only after this wake was struck
        // off: a journal that cannot be written would otherwise send the same wake for ever.
        if othersOwed, !hasPendingDDCRestores { payDebtIfIdle() }
        if !hasPendingDDCRestores {
            retireWatchdog()
            wakeFailed = false
            luminanceRestoreFailed = false
        }
        refreshDebtState()
        settleOffWaiters(key: key, succeeded: succeeded)
        onChange?()
    }

    // MARK: External LCD DDC luminance dimming (VCP 0x10 = 0, never disconnects HPD)

    private func dimIfPlanned(_ display: DisplaySnapshot, _ plan: DisplayPlan) {
        guard configuration().dimExternalLCD, plan.mode == .overlay, !plan.ddcStandby,
              display.kind == .lcd, !display.isAmbiguous,
              luminances[display.id] == nil, !luminanceSkipped.contains(display.id),
              // A monitor that did not take standby well gets no other write in this session, and one that still
              // owes a wake may be asleep.
              !model.quarantinedStandbyIDs.contains(display.id), ledger.obligation(for: display)?.ddcStandby != true,
              // A monitor that is about to rest is not dimmed first, see `beginRestIfDue`.
              !willRest(display, plan),
              DDCPolicy.canVerify(now: now, lastWake: lastWake) else { return }
        enterLuminanceDim(display)
    }

    /// Once a minute: is the backlight still where DeskVeil put it?
    private func checkLuminance(_ display: DisplaySnapshot) {
        let id = display.id
        guard configuration().dimExternalLCD, let record = luminances[id], record.phase == .sent,
              DDCPolicy.canVerify(now: now, lastWake: lastWake), let ticket = model.ticket(),
              luminanceHolds[id]?.beginCheck(at: now) == true else { return }
        let conditions = LuminanceGuard(session: ticket.session, epoch: model.epoch, displayID: id, route: record.target.route)
        commander.checkLuminance(record.target, guard: conditions) { [weak self] result in
            guard let self, self.model.honors(ticket), self.luminances[id]?.phase == .sent else { return }
            switch result {
            case .held: self.recordLuminance(.held, for: id)
            case .unanswered: self.recordLuminance(.unanswered, for: id)
            case .cancelled: break
            case .raised(let laneTicket):
                // The read took a while. The journal and the watchdog are looked at again before the write.
                self.checkSupervision()
                self.publishContext()
                guard self.isSupervised, self.configuration().dimExternalLCD,
                      let display = self.display(id), self.ledger.permitsDDCLuminance(on: display) else { return }
                self.luminanceHolds[id]?.beginCorrection()
                self.commander.sendLuminanceZero(record.target, ticket: laneTicket, guard: conditions) { [weak self] outcome in
                    if outcome == .cancelled { self?.luminanceHolds[id]?.refundCorrection() }
                    guard let self, self.model.honors(ticket), self.luminances[id]?.phase == .sent else { return }
                    switch outcome {
                    case .sent: self.recordLuminance(.corrected, for: id)
                    case .failed: self.recordLuminance(.correctionFailed, for: id)
                    case .cancelled: break
                    }
                }
            }
        }
    }

    private func recordLuminance(_ outcome: LuminanceHold.Outcome, for id: String) {
        let before = luminanceHolds[id]?.isConfirmed
        luminanceHolds[id]?.record(outcome)
        if before != luminanceHolds[id]?.isConfirmed { onChange?() }
    }

    private func enterLuminanceDim(_ display: DisplaySnapshot) {
        guard isSupervised, let ticket = model.ticket() else { return }
        let target = DDCCommander.Target(key: Self.laneKey(display.fingerprint, route: display.route), cgID: display.cgID, route: display.route)
        let conditions = LuminanceGuard(session: ticket.session, epoch: model.epoch, displayID: display.id, route: display.route)
        guard conditions.permits(standbyContext) else { return }
        luminances[display.id] = LuminanceRecord(phase: .preparing, target: target, fingerprint: display.fingerprint, baseline: 0, conditions: conditions, attempt: nextAttempt())
        let id = display.id
        let attempt = ddcAttempts
        commander.prepareLuminance(target) { [weak self] readiness in
            guard self?.luminances[id]?.attempt == attempt else { return }
            self?.luminancePrepared(id, readiness: readiness, ticket: ticket)
        }
    }

    private func luminancePrepared(_ id: String, readiness: DDCCommander.LuminanceReadiness, ticket: SessionTicket) {
        guard model.honors(ticket), let record = luminances[id], record.phase == .preparing else { return }
        switch readiness {
        case .ready(let baseline, let laneTicket):
            guard record.conditions.permits(standbyContext), let display = display(id) else {
                commander.cancelPending(key: record.target.key)
                luminances[id] = nil
                return
            }
            guard configuration().dimExternalLCD else {
                commander.cancelPending(key: record.target.key)
                luminances[id] = nil
                return
            }
            // Baseline-before-mutation: commit original VCP 0x10 value to the recovery journal first.
            let persisted: UInt16
            var createdDebt = true
            if let existing = ledger.obligation(for: display)?.ddcLuminance {
                persisted = existing
                createdDebt = false
            } else {
                guard ledger.commit(epoch: model.epoch, { $0.recordDDCLuminance(baseline, for: display) }),
                      let saved = ledger.obligation(for: display)?.ddcLuminance else {
                    commander.cancelPending(key: record.target.key)
                    luminances[id] = nil
                    luminanceSkipped.insert(id)
                    return
                }
                persisted = saved
            }
            var updated = record
            updated.phase = .sending
            updated.baseline = persisted
            updated.createdDebt = createdDebt
            luminances[id] = updated
            // A level owed from before is written back whether or not this dim ever goes out.
            if createdDebt { dimmedThisRun.insert(record.target.key) } else { dimmedThisRun.remove(record.target.key) }
            laneLuminances[record.target.key] = updated.restore
            publishContext()
            commander.sendLuminanceZero(record.target, ticket: laneTicket, guard: record.conditions) { [weak self] outcome in
                guard self?.luminances[id]?.attempt == record.attempt else { return }
                self?.luminanceSent(id, outcome: outcome, ticket: ticket)
            }
        case .cancelled:
            luminances[id] = nil
        case .notDimmable, .noEndpoint:
            luminances[id] = nil
            luminanceSkipped.insert(id)
        }
        onChange?()
    }

    private func luminanceSent(_ id: String, outcome: DDCCommander.LuminanceOutcome, ticket: SessionTicket) {
        // After a cancelled prompt a new dim may already be under way. This result is not about that one.
        guard model.honors(ticket), let record = luminances[id], record.phase == .sending else { return }
        switch outcome {
        case .sent:
            luminances[id]?.phase = .sent
            if luminanceHolds[id] == nil { luminanceHolds[id] = LuminanceHold(sentAt: now) }
            luminanceHolds[id]?.resumed(at: now)
        case .cancelled:
            luminances[id] = nil
            if record.createdDebt {
                ledger.commit(epoch: model.epoch) { $0.clearDDCLuminance(fingerprint: record.fingerprint, route: record.target.route) }
            }
        case .failed:
            luminances[id] = nil
            luminanceSkipped.insert(id)
            sendLuminanceRestore(record.restore)
        }
        onChange?()
    }

    private func withdrawUnplannedLuminances() {
        let context = standbyContext
        for (id, record) in luminances {
            let planned = plans.contains { $0.displayID == id && $0.target && $0.mode == .overlay && !$0.ddcStandby }
            if record.phase == .preparing, !record.conditions.permits(context) {
                commander.cancelPending(key: record.target.key)
                luminances[id] = nil
            } else if record.phase.owesWake, !planned, let display = display(id) {
                commander.cancelPending(key: record.target.key)
                luminances[id] = nil
                sendLuminanceRestore(DeferredLuminance(fingerprint: record.fingerprint, cgID: display.cgID, route: record.target.route, value: record.baseline))
            }
        }
    }

    /// False when another monitor sits on the port, so nothing will be sent.
    @discardableResult
    private func sendLuminanceRestore(_ restore: DeferredLuminance) -> Bool {
        let key = Self.laneKey(restore.fingerprint, route: restore.route)
        let owed = DisplayObligation(fingerprint: restore.fingerprint, name: "", ddcLuminance: restore.value, route: restore.route)
        if inventoryFailure == nil, owed.owner(in: displays) == nil, owed.portTakenByAnother(in: displays) { return false }
        guard luminanceRestoresInFlight.insert(key).inserted else { return true }
        let target = DDCCommander.Target(key: key, cgID: restore.cgID, route: restore.route)
        commander.restoreLuminance(target, value: restore.value, force: !dimmedThisRun.contains(key)) { [weak self] outcome in
            self?.luminanceRestoreFinished(restore, key: key, outcome: outcome)
        }
        return true
    }

    private func luminanceRestoreFinished(_ restore: DeferredLuminance, key: String, outcome: DDCCommander.LuminanceRestoreOutcome) {
        luminanceRestoresInFlight.remove(key)
        let succeeded = outcome != .failed
        if succeeded {
            dimmedThisRun.remove(key)
            laneLuminances[key] = nil
            if ledger.committed != nil {
                ledger.commit(epoch: model.epoch) { $0.clearDDCLuminance(fingerprint: restore.fingerprint, route: restore.route) }
            } else if let expected = idleDebt {
                switch try? store.amend(expecting: expected, { $0.clearDDCLuminance(fingerprint: restore.fingerprint, route: restore.route) }) {
                case .saved(let written): idleDebt = written.ownership
                case .cleared: idleDebt = nil
                case .superseded, nil: break
                }
            }
        } else {
            luminanceRestoreFailed = true
        }
        if authPreparation != nil {
            authPreparation?.wakeFinished("lum:\(key)", succeeded: succeeded)
            continueAuth(authAttempt)
        }
        if !hasPendingDDCRestores {
            retireWatchdog()
            wakeFailed = false
            luminanceRestoreFailed = false
        }
        refreshDebtState()
        settleOffWaiters(key: "lum:\(key)", succeeded: succeeded)
        onChange?()
    }

    // MARK: Input and cursor

    private func startInput() {
        shield.policy = InputPolicy()
        if shield.start() {
            releaseEscapeFallback()
        } else if !escapeFallback {
            // Without Accessibility there is no tap to see Esc, so Esc is claimed as a global shortcut instead.
            // The handler carries the session it was registered for, like a reveal queued by the tap.
            let origin = model.session
            escapeFallback = hotkeys.register(id: Self.escapeHotkeyID, keyCode: UInt32(InputPolicy.escapeKeyCode), modifiers: 0) { [weak self] in
                self?.revealFromInput(.owner, origin: origin)
            }
        }
    }

    private func releaseEscapeFallback() {
        guard escapeFallback else { return }
        hotkeys.unregister(id: Self.escapeHotkeyID)
        escapeFallback = false
    }

    /// Hides the pointer once per session. The lease is only taken when the system counted the hide, so a
    /// failed hide is retried and never answered with an unmatched show.
    private func hideCursor() {
        guard cursor.acquire() else { return }
        let background = CursorControl.allowBackgroundControl()
        let hidden = CursorControl.hide()
        cursor.confirmHide(hidden)
        cursorFault = hidden ? (background ? nil : "background_control_unavailable") : "hide_failed"
    }

    /// A successful hide can be undone by the system later, and nothing reports it, so the pointer is looked at
    /// on every pass.
    private func rehideCursorIfSeen() {
        guard let visible = CursorControl.isVisible, cursor.mustRehide(seenVisible: visible), cursor.suspend() else { return }
        CursorControl.allowBackgroundControl()
        let shown = CursorControl.show()
        cursor.confirmSuspend(shown)
        if shown, cursor.resume() { cursor.confirmResume(CursorControl.hide()) }
    }

    /// The system refused to show the pointer when the session ended. Tried again once a second, five times.
    private func retryOwedCursorShow() {
        cursorRetryTimer?.invalidate()
        cursorRetryTimer = nil
        guard cursor.owesShow, cursorRetries < 5 else { return }
        cursorRetries += 1
        cursorRetryTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.cursor.owesShow else { return }
                self.cursor.confirmOwedShow(CursorControl.show())
                self.retryOwedCursorShow()
                self.onChange?()
            }
        }
    }

    // MARK: Holding

    private func startHolding() {
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.hold() }
        }
        hold()
    }

    /// Runs twice a second while veiled. Each pass is a handful of reads and at most a few writes.
    private func hold() {
        guard model.isArmed, model.state != .auth else { return }
        // Never fight the macOS Lock Screen: auto-reveal before touching brightness, keyboard or cursor.
        if SessionLockRule.blocksArm(state: SystemSession.current()) {
            handleSystemLock(.sessionStateLocked)
            return
        }
        checkSupervision()
        publishContext()
        if now - lastPowerVerifyAt >= 30 {
            _ = power.verifyLive()
            lastPowerVerifyAt = now
        }
        if !power.isHeld {
            power.hold()
            lastPowerVerifyAt = now
        }
        if !cursor.isHeld { hideCursor() }
        // A hide that failed after the prompt left the pointer visible. Tried again on every pass.
        if cursor.needsRehide { cursor.confirmResume(CursorControl.hide()) }
        rehideCursorIfSeen()
        beginRestIfDue()
        for plan in plans where plan.target && plan.touchesHardware {
            checkSupervision()
            guard isSupervised else { break }
            guard let display = display(plan.displayID) else { continue }
            if plan.zeroBrightness, ledger.permitsBrightness(on: display), let value = DisplayBrightness.get(display.cgID), value > 0.004 {
                // Auto-brightness and wake both raise the backlight again.
                note(display.id, "brightness_write_failed", failed: !DisplayBrightness.set(display.cgID, to: 0))
            }
            if plan.zeroGamma { holdZeroTable(display) }
            if plan.ddcStandby, standby[display.id] == nil { enterStandby(display) }
        }
        for plan in plans where plan.target && isSupervised {
            guard let display = display(plan.displayID) else { continue }
            dimIfPlanned(display, plan)
            checkLuminance(display)
        }
        holdKeyboard()
        let shielded = shield.isActive
        if !shielded { startInput() }
        let before = model.state
        _ = model.handle(.inputShieldChanged(shielded: shield.isActive))
        if before != model.state { onChange?() }
    }

    /// Another app or a display reset can load a table again, and nothing announces it. Only a table that was
    /// read and is not zero is written over.
    private func holdZeroTable(_ display: DisplaySnapshot) {
        guard inventoryFailure == nil, let saved = ledger.obligation(for: display)?.gamma,
              let table = DisplayGamma.read(display.cgID) else { return }
        note(display.id, "gamma_write_failed",
             failed: !table.isAllZero && !DisplayGamma.writeZero(to: display.cgID, samples: saved.red.count))
    }

    /// A display that no longer gets a zero table but stays connected, one that left a mirror group for example,
    /// has its own table written back. The debt stays in the journal until the reveal.
    private func withdrawUnplannedTables() {
        for display in displays where !plans.contains(where: { $0.displayID == display.id && $0.target && $0.zeroGamma }) {
            guard let saved = ledger.obligation(for: display)?.gamma, DisplayGamma.read(display.cgID)?.isAllZero == true else { continue }
            DisplayGamma.write(saved, to: display.cgID)
        }
    }

    private func holdKeyboard() {
        // Without a watchdog or hardware-mode built-in target, the keyboard backlight is never written.
        guard isSupervised, let keyboard,
              plans.contains(where: { $0.target && $0.touchesHardware && display($0.displayID)?.isBuiltIn == true }) else { return }
        let level = keyboard.brightness
        guard level.isFinite, level > 0.001 else { return }
        // Synthetic events relight an idle-dimmed keyboard, so the backlight is held, not set once. The first
        // non-zero reading is the owner's real level; an idle-dimmed zero must never become the baseline.
        if !ledger.permitsKeyboard(id: keyboard.keyboardID) {
            // Carried debt for a different keyboard ID must neither be overwritten nor authorize zeroing this one.
            guard !ledger.hasKeyboardObligation else { return }
            guard level <= 1, now >= keyboardRetryAt else { return }
            // The baseline is saved first. Until that has worked the backlight is not touched at all.
            guard ledger.commit(epoch: model.epoch, { $0.recordKeyboard(id: keyboard.keyboardID, brightness: level) }),
                  ledger.permitsKeyboard(id: keyboard.keyboardID) else {
                sessionFaults["keyboard-backlight"] = "baseline_not_saved"
                keyboardRetryAt = now + 5
                return
            }
            sessionFaults["keyboard-backlight"] = nil
        }
        // Recheck watchdog liveness after any blocking journal write before zeroing the keyboard (F-08).
        checkSupervision()
        guard isSupervised else { return }
        keyboard.set(0)
    }

    // MARK: System lock & topology

    /// Automatically reveals the veil the moment macOS locks, switches users or puts displays to sleep,
    /// so the Lock Screen stays bright and unlocking lands cleanly on the desktop without a second black screen.
    private func handleSystemLock(_ trigger: LockInterruptTrigger) {
        guard SessionLockRule.shouldAutoReveal(isArmed: model.isArmed, trigger: trigger) else { return }
        lastAutoRevealMessage = switch trigger {
        case .screensSlept: "The display went to sleep, so DeskVeil revealed automatically."
        case .sessionResigned: "Switched away from your macOS session, so DeskVeil revealed automatically."
        case .screenLocked, .sessionStateLocked: "macOS locked, so DeskVeil revealed automatically."
        }
        reveal(.emergency)
    }

    /// Display change, wake and the delayed re-check all come through here.
    private func reconcile() {
        let listed = refreshDisplays()
        if model.isArmed {
            // A failed query keeps every cover, plan and obligation as it was. The re-check asks again.
            if listed { reconcileArmed() }
            scheduleSettle()
        } else if listed {
            payDebtIfIdle()
        }
        onChange?()
    }

    private func woke() {
        lastWake = now
        if SessionLockRule.blocksArm(state: SystemSession.current()) {
            if model.isArmed {
                handleSystemLock(.sessionStateLocked)
                return
            }
        } else if model.isArmed {
            _ = power.verifyLive()
            lastPowerVerifyAt = now
            if !power.isHeld { power.hold() }
        }
        reconcile()
    }

    /// The whole path for a changed layout: targets, covers, baselines, then hardware.
    private func reconcileArmed() {
        checkSupervision()
        // The prompt host is fitted to the new layout before anything else, with its clear rectangle closed.
        auth.refit()
        if let authSurface, !displays.contains(where: { $0.cgID == authSurface.hostCGID && $0.isOnline && $0.isActive }) {
            // The display with the prompt left or stopped drawing. The prompt has nowhere to show, so the
            // session goes back to black.
            auth.cancel()
            authFinished(false)
        }
        // Without supervision a new display gets the cover only.
        let connected = DisplayInventory.capabilities(of: displays)
        let capabilities = isSupervised ? connected : [:]
        ddcCapable = Set(connected.filter(\.value.ddc).keys)
        plans = StrategyResolver.reconcile(request, displays: displays, capabilities: capabilities, previous: plans,
                                           quarantined: model.quarantinedStandbyIDs)
        syncCovers()
        rollBackStandbyIfDrifted()
        _ = model.handle(.topologyChanged(targets: Set(plans.filter(\.target).map(\.displayID))))
        withdrawUnplannedStandbys()
        withdrawUnplannedLuminances()
        withdrawUnplannedTables()
        publishContext()
        ensureBaselines()
        ensureKeyboard()
        applyHardware()
    }

    /// AppKit and the display pipeline settle a moment after the callback, so the layout is read once more.
    private func scheduleSettle() {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    private func settle() {
        guard model.isArmed else { return }
        guard refreshDisplays() else {
            // Still no display list. Ask again; the session stays as it is meanwhile.
            scheduleSettle()
            onChange?()
            return
        }
        reconcileArmed()
        _ = model.handle(.reconcileFinished(epoch: model.epoch, inputShielded: shield.isActive))
        runCaptureProbe()
        onChange?()
    }

    // MARK: Reveal

    public func reveal(_ trigger: RevealTrigger) {
        for effect in model.handle(.reveal(trigger)) {
            switch effect {
            case .beginAuth: beginAuth()
            case .beginRestore: restore()
            default: break
            }
        }
    }

    /// A reveal that was queued while `origin`'s session was shielded. If that session has ended since, the
    /// key press was not meant for whatever is armed now and is dropped.
    private func revealFromInput(_ trigger: RevealTrigger, origin: String?) {
        guard model.owns(callbackFrom: origin) else { return }
        reveal(trigger)
    }

    /// The shortcut and the menu button: veil when idle, reveal when veiled.
    @discardableResult
    public func toggle() -> VeilResponse? {
        if model.isArmed {
            reveal(.owner)
            return nil
        } else if model.state == .idle || model.state == .pending {
            return arm()
        }
        return nil
    }

    /// `desk-veil off`: the emergency path. It never asks for authentication. The answer waits for monitor
    /// wakes that are under way, for at most three seconds, so it can say whether anything is still owed.
    public func off(completion: @escaping @MainActor (VeilResponse) -> Void) {
        let ended = model.isArmed ? model.session : nil
        reveal(.emergency)
        payDebtIfIdle()
        guard hasPendingDDCRestores else {
            completion(status(.off))
            return
        }
        nextWaiterID += 1
        let id = nextWaiterID
        let pendingKeys = wakesInFlight.union(luminanceRestoresInFlight.map { "lum:\($0)" })
        let outcome = OffOutcome(session: ended, wakes: pendingKeys, otherDebt: debtBesidesWakesInFlight())
        offWaiters.append(OffWaiter(id: id, outcome: outcome, completion: completion))
        Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.answerOff(id) }
        }
    }

    /// Whether the journal owes anything other than DDC restores currently in flight.
    private func debtBesidesWakesInFlight() -> Bool {
        guard let journal = try? store.load() else { return Diagnostics.recovery(store: store).state != .clean }
        if journal.keyboard != nil { return true }
        return journal.displays.contains { owed in
            let lane = Self.laneKey(owed.fingerprint, route: owed.route)
            return owed.brightness != nil || owed.gamma != nil
                || (owed.ddcStandby && !wakesInFlight.contains(lane))
                || (owed.ddcLuminance != nil && !luminanceRestoresInFlight.contains(lane))
        }
    }

    private func settleOffWaiters(key: String, succeeded: Bool) {
        for index in offWaiters.indices { offWaiters[index].outcome.wakeFinished(key, succeeded: succeeded) }
        for waiter in offWaiters where waiter.outcome.isSettled { answerOff(waiter.id) }
    }

    /// Answers one `off`. If another session has started meanwhile, the answer says what this request achieved
    /// and nothing about that session.
    private func answerOff(_ id: Int) {
        guard let index = offWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = offWaiters.remove(at: index)
        guard model.state != .idle, model.state != .pending else {
            waiter.completion(status(.off))
            return
        }
        var response = inactiveStatus(.off, appChecks: appChecks(), recovery: waiter.outcome.recovery)
        if response.message == nil { response.message = "Revealed. Another session has started since." }
        waiter.completion(response)
    }

    private func endAuthPreparation() {
        authAttempt += 1
        authPreparation = nil
        authPreparationTimer?.invalidate()
        authPreparationTimer = nil
    }

    private func beginAuth() {
        guard let surface = AuthSurface.select(displays), auth.present(on: surface.hostCGID) else {
            // Nowhere to show a prompt. The session stays veiled; the emergency paths still reveal.
            authFinished(false)
            return
        }
        // The host is up, black and key. Physical input stays blocked until the prompt itself is on screen.
        authSurface = surface
        shield.policy.phase = .awaitingPrompt
        covers.setAbsorbsMouse(true)
        syncCovers()
        endAuthPreparation()
        let attempt = authAttempt
        authPreparation = lift(surface)
        authPreparationTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.authAttempt == attempt else { return }
                self.authPreparation?.timedOut()
                self.continueAuth(attempt)
            }
        }
        onChange?()
        continueAuth(attempt)
    }

    /// Asks the owner only once every physical sink of the prompt's surface has its light back. If one of them
    /// could not be restored, the prompt would be unreadable, so the session returns to black instead.
    private func continueAuth(_ attempt: Int) {
        guard attempt == authAttempt, model.state == .auth, let preparation = authPreparation else { return }
        switch preparation.verdict {
        case .waiting:
            return
        case .failed(let reason):
            sessionFaults["auth"] = reason
            authFinished(false)
        case .ready:
            sessionFaults["auth"] = nil
            authPreparation = nil
            authPreparationTimer?.invalidate()
            authPreparationTimer = nil
            // Moved once, so the owner finds it next to the prompt. After that it goes wherever it is moved.
            if let surface = authSurface, CursorControl.isOn(surface.hostCGID) == false {
                CursorControl.center(on: surface.hostCGID)
            }
            syncPromptPointer()
            onChange?()
            auth.authenticate { [weak self] success in
                guard let self, self.authAttempt == attempt else { return }
                self.authFinished(success)
            }
        }
    }

    /// Shows the pointer on the prompt's display and hides it on every other one, which is black. An unreadable
    /// position counts as being there: a prompt without a pointer could not be clicked.
    private func syncPromptPointer() {
        guard model.state == .auth, authPreparation == nil, let surface = authSurface else { return }
        switch cursor.promptAction(onPromptDisplay: CursorControl.isOn(surface.hostCGID) ?? true) {
        case .show:
            if cursor.suspend() { cursor.confirmSuspend(CursorControl.show()) }
        case .hide:
            if cursor.resume() { cursor.confirmResume(CursorControl.hide()) }
        case .none:
            break
        }
    }

    /// The prompt's own window came up or went away. Physical keys reach it only while it is there.
    private func promptActivityChanged(_ active: Bool) {
        guard model.state == .auth else { return }
        shield.policy.phase = active ? .authenticating : .awaitingPrompt
    }

    /// Makes the prompt readable on every physical sink of its surface: backlight, transfer table and power
    /// come back for the duration. The values stay in the journal, and `applyHardware` takes them away again
    /// if the prompt is cancelled. The result says whether each of them really came back.
    private func lift(_ surface: AuthSurface) -> AuthPreparation {
        var preparation = AuthPreparation()
        for member in surface.members {
            let owed = ledger.obligation(for: member)
            if let brightness = owed?.brightness {
                let written = DisplayBrightness.set(member.cgID, to: brightness)
                let readBack = DisplayBrightness.get(member.cgID).map { abs($0 - brightness) <= 0.02 } ?? true
                preparation.record("brightness", succeeded: written && readBack)
            }
            if let gamma = owed?.gamma {
                preparation.record("gamma", succeeded: DisplayGamma.write(gamma, to: member.cgID))
            }
            // A monitor that was only being asked for its power state has not been touched, and is not powered on.
            // A wake is owed where the journal lists the standby, whether this attempt or an earlier one sent it.
            var wake = owed.flatMap { $0.ddcStandby ? DeferredWake(fingerprint: $0.fingerprint, cgID: member.cgID, route: $0.route) : nil }
            if let record = standby[member.id] {
                commander.cancelPending(key: record.target.key)
                standby[member.id] = nil
                if record.phase.owesWake {
                    wake = DeferredWake(fingerprint: record.fingerprint, cgID: member.cgID, route: record.target.route)
                }
            }
            if let wake {
                if sendWake(wake) {
                    preparation.awaitWake(Self.laneKey(wake.fingerprint, route: wake.route))
                } else {
                    preparation.record("ddc_wake", succeeded: false)
                }
            }
            var level = owed.flatMap { owed in
                owed.ddcLuminance.map { DeferredLuminance(fingerprint: owed.fingerprint, cgID: member.cgID, route: owed.route, value: $0) }
            }
            if let record = luminances[member.id] {
                commander.cancelPending(key: record.target.key)
                luminances[member.id] = nil
                if record.phase.owesWake {
                    level = DeferredLuminance(fingerprint: record.fingerprint, cgID: member.cgID, route: record.target.route, value: record.baseline)
                }
            }
            if let level {
                if sendLuminanceRestore(level) {
                    preparation.awaitWake("lum:\(Self.laneKey(level.fingerprint, route: level.route))")
                } else {
                    preparation.record("ddc_luminance", succeeded: false)
                }
            }
        }
        // A password is typed on the keyboard, so its backlight comes back too (only for the matching keyboard).
        if let owed = ledger.committed?.keyboard, let keyboard, keyboard.keyboardID == owed.keyboardID {
            keyboard.set(owed.brightness)
        }
        return preparation
    }

    private func authFinished(_ success: Bool) {
        endAuthPreparation()
        for effect in model.handle(success ? .authSucceeded : .authFailed) {
            switch effect {
            case .beginRestore:
                restore()
            case .resumeShield:
                // The cover comes back before the host leaves, so the surface is never bare.
                authSurface = nil
                syncCovers()
                auth.dismiss()
                shield.policy.phase = .shielding
                covers.setAbsorbsMouse(false)
                if cursor.resume() { cursor.confirmResume(CursorControl.hide()) }
                applyHardware()
                hold()
                onChange?()
            default:
                break
            }
        }
        if model.state != .auth, authSurface != nil {
            authSurface = nil
            auth.dismiss()
        }
    }

    private func restore() {
        endAuthPreparation()
        holdTimer?.invalidate()
        holdTimer = nil
        settleTimer?.invalidate()
        settleTimer = nil
        let endedProbe = probe
        probe = nil
        endedProbe?.timer.invalidate()

        // No standby may go out from here on. A wake queued below runs after any write already on the wire.
        commander.cancelPending()

        // Hardware comes back under the covers, so the reveal shows a finished desktop, not a brightening one.
        // Monitors are woken on their own queues, at quit as well: nothing here waits on one.
        var debtRemains = false
        if let journal = ledger.committed {
            let outcome = HardwareRestorer.restore(journal, paths: paths, ddc: .deferred)
            debtRemains = outcome.remaining != nil || outcome.failures > 0 || outcome.superseded
            idleDebt = outcome.superseded ? nil : outcome.remaining?.ownership
            ledger.close()
            outcome.deferredWakes.forEach { sendWake($0) }
            outcome.deferredLuminances.forEach { sendLuminanceRestore($0) }
        }
        // Every monitor a standby or luminance dim of this run may have reached is restored through the endpoint
        // its lane kept, including one whose write is on the wire right now.
        for key in commander.attemptedKeys() {
            if let wake = laneWakes[key] { sendWake(wake) }
        }
        for key in commander.attemptedLuminanceKeys() {
            if let restore = laneLuminances[key] { sendLuminanceRestore(restore) }
        }

        shield.stop()
        shield.sessionID = nil
        releaseEscapeFallback()
        if cursor.release() {
            cursor.confirmRelease(CursorControl.show())
            cursorRetries = 0
            retryOwedCursorShow()
        }
        covers.setAbsorbsMouse(false)
        covers.removeAll()
        auth.cancel()
        authSurface = nil
        power.release()
        // The watchdog leaves once every wake has succeeded. Until then it stays behind the journal.
        retiringWatchdog?.finish()
        retiringWatchdog = watchdog
        watchdog = nil
        supervision.ended()
        retireWatchdog()
        keyboard = nil
        plans = []
        standby = [:]
        luminances = [:]
        luminanceSkipped = []
        _ = model.handle(.restoreFinished(debtRemains: debtRemains))
        refreshDisplays()
        publishContext()
        onChange?()
        endedProbe?.completion(.failure(.probe, .unavailable, "The probe was ended by a reveal before it was measured.", state: model.state))
    }

    /// Brings the reducer in line with the journal while no session runs.
    private func refreshDebtState() {
        guard model.state == .idle || model.state == .pending else { return }
        _ = model.handle(.debtChanged(remains: Diagnostics.recovery(store: store).state != .clean))
    }

    /// When idle, pays whatever the journal still lists for displays that are connected now.
    private func payDebtIfIdle() {
        guard model.state == .idle || model.state == .pending else { return }
        if let stale = try? store.load(), stale.hasObligations {
            let outcome = HardwareRestorer.restore(stale, paths: paths, ddc: .deferred)
            idleDebt = outcome.superseded ? nil : outcome.remaining?.ownership
            outcome.deferredWakes.forEach { sendWake($0) }
            outcome.deferredLuminances.forEach { sendLuminanceRestore($0) }
        }
        refreshDebtState()
    }

    /// Called when the app quits. A veil never outlives the process that can lift it.
    ///
    /// Wakes run on the monitors' own queues. The main run loop keeps turning for at most 2.5 seconds so their
    /// results can arrive. A wake that has not succeeded by then stays in the journal, and the watchdog, which
    /// is only dismissed after a successful wake, restores it once this process is gone.
    public func shutdown() {
        model.beginShutdown()
        if model.isArmed { reveal(.emergency) }
        let deadline = Date().addingTimeInterval(2.5)
        while hasPendingDDCRestores, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        observer.stop()
    }

    // MARK: Probe

    /// `desk-veil probe --live`: veils for two seconds, reports what was measured and reveals again.
    public func liveProbe(_ probeRequest: ArmRequest, completion: @escaping @MainActor (VeilResponse) -> Void) {
        if model.isTerminating {
            completion(.failure(.probe, .unavailable, "DeskVeil is quitting.", state: .unavailable))
            return
        }
        guard model.state == .idle else {
            completion(.failure(.probe, .unavailable, "A live probe needs an idle session.", state: model.state))
            return
        }
        var unauthenticated = probeRequest
        unauthenticated.requireAuth = false
        let armed = arm(unauthenticated, op: .probe, isProbe: true)
        guard let ticket = model.ticket() else {
            completion(armed)
            return
        }
        // The timer belongs to this session alone. A reveal cancels it, and it checks its ticket when it fires,
        // so it can never reveal a session that was started afterwards.
        let timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.probeElapsed(ticket) }
        }
        probe = PendingProbe(ticket: ticket, timer: timer, completion: completion)
    }

    private func probeElapsed(_ ticket: SessionTicket) {
        guard let pending = probe, pending.ticket == ticket else { return }
        probe = nil
        guard model.honors(ticket) else {
            pending.completion(.failure(.probe, .unavailable, "The probe session ended before it was measured.", state: model.state))
            return
        }
        var measured = status(.probe)
        reveal(.emergency)
        measured.message = "Veiled for 2 seconds, then revealed. Fields describe the veiled state."
        pending.completion(measured)
    }

    private func runCaptureProbe() {
        let epoch = model.epoch
        captureProbes += 1
        let probe = captureProbes
        Task { @MainActor [weak self] in
            let luma = await CaptureProbe.meanLuma()
            guard let self, self.model.isArmed, self.model.epoch == epoch,
                  self.captureProbes == probe else { return }
            for display in self.displays {
                self.capture[display.id] = CaptureProbe.verdict(luma: luma[display.cgID])
            }
            self.onChange?()
        }
    }

    // MARK: Status

    /// Checks about this app: its permissions and whether its toggle shortcut works.
    private func appChecks() -> [Check] {
        Diagnostics.systemChecks(subject: "app").filter { $0.key.hasPrefix("app.") } + [
            Check(key: "toggle.key", result: toggleHotkeyFault == nil ? .pass : .fail,
                  reason: toggleHotkeyFault?.rawValue ?? "registered"),
        ]
    }

    /// `recovery` replaces the reading of the journal, for an answer about a session that is no longer the
    /// one the journal belongs to.
    private func inactiveStatus(_ op: VeilOperation, appChecks: [Check], recovery override: RecoveryState? = nil) -> VeilResponse {
        let recovery = override.map { (state: $0, journal: RecoveryJournal?.none) } ?? Diagnostics.recovery(store: store)
        var checks = appChecks
        var live: [DisplaySnapshot] = []
        var note: String?
        var listed = true
        switch readInventory() {
        case .displays(let found):
            live = found
            if found.isEmpty { note = "No displays are connected." }
        case .failed(let code):
            checks.append(Diagnostics.enumerationCheck(code: code))
            note = "The display list could not be read."
            listed = false
        }
        if cursor.owesShow { checks.append(Check(key: "cursor", result: .fail, reason: "show_failed")) }
        let sessionState = SystemSession.current()
        if sessionState.isLocked {
            checks.append(Check(key: "session.lock", result: .fail, reason: sessionState.reasonToken))
        }
        let settings = configuration()
        if settings.dimExternalLCD || settings.restExternalDisplays {
            let caps = DisplayInventory.capabilities(of: live)
            for display in live where caps[display.id]?.ddc == true {
                let plan = StrategyResolver.automatic(for: display, caps: caps[display.id] ?? DisplayCapabilities())
                if settings.restExternalDisplays,
                   ExternalRest.applies(to: display, plan: plan, request: ArmRequest(), ddc: true, excluded: []) {
                    checks.append(Check(id: display.id, key: "backend.ddc-rest", result: .pass, reason: "will_rest"))
                    continue
                }
                guard settings.dimExternalLCD, display.kind == .lcd, !display.isAmbiguous else { continue }
                checks.append(Check(id: display.id, key: "backend.ddc-dim", result: .pass, reason: "will_dim_luminance"))
            }
        }
        // The exit code and state follow the journal: owed restores never read as success.
        var response = VeilResponse.inactive(op, recovery: recovery.state, epoch: model.epoch,
                                             displays: Diagnostics.idleReports(live, journal: recovery.journal), checks: checks)
        // A list that could not be read is not an empty desk, and it is not success either.
        if !listed, response.exit == .ok { response.exit = .failure }
        if response.message == nil { response.message = note ?? lastAutoRevealMessage }
        return response
    }

    /// Why a targeted display is not as dark as its plan says, or nil when it is.
    private func fault(of display: DisplaySnapshot, plan: DisplayPlan, protected: Set<String>) -> String? {
        if !protected.contains(display.id) { return "cover_missing" }
        if let reason = baselineFaults[display.id] ?? backendFaults[display.id] ?? standbyFaults[display.id] { return reason }
        if plan.zeroBrightness, !ledger.permitsBrightness(on: display) { return "baseline_not_saved" }
        if plan.zeroGamma, !ledger.permitsGamma(on: display) { return "baseline_not_saved" }
        return nil
    }

    public func status(_ op: VeilOperation = .status) -> VeilResponse {
        let appChecks = appChecks()
        guard model.isArmed || model.state == .restoring else { return inactiveStatus(op, appChecks: appChecks) }

        // Coverage is read from the windows that exist, not from the plan. The authentication host counts for
        // the surface it stands on.
        var installed = covers.coveredIDs
        if let authSurface, auth.isHostVisible { installed.insert(authSurface.hostCGID) }
        let protected = CoverageRule.protected(displays: displays, plans: plans, installed: installed)
        let groups = MirrorResolver.groupByDisplayID(displays)
        var checks = appChecks

        let reports: [DisplayReport] = displays.map { display in
            let plan = plans.first { $0.displayID == display.id } ?? .untargeted(display.id)
            let owed = ledger.committed?.displays.contains { $0.fingerprint == display.fingerprint && !$0.isEmpty } ?? false
            let reason = plan.target ? fault(of: display, plan: plan, protected: protected) : nil
            if let reason { checks.append(Check(id: display.id, key: "backend", result: .fail, reason: reason)) }
            if let fallback = plan.fallbackReason { checks.append(Check(id: display.id, key: "mode", result: .na, reason: fallback)) }
            if display.isAmbiguous {
                checks.append(Check(id: display.id, key: "identity", result: .unknown, reason: "identical_monitor_cover_only"))
            }
            if luminances[display.id]?.phase == .sent {
                let confirmed = luminanceHolds[display.id]?.isConfirmed ?? true
                checks.append(Check(id: display.id, key: "backend.ddc-dim", result: confirmed ? .pass : .unknown,
                                    reason: confirmed ? "luminance_dimmed" : "luminance_not_confirmed"))
            }
            if let reason = restAbandoned[display.id], isAutomatic(display.id) {
                checks.append(Check(id: display.id, key: "backend.ddc-rest", result: .na, reason: reason))
            }
            if willRest(display, plan) {
                checks.append(Check(id: display.id, key: "backend.ddc-rest", result: .pass, reason: "rest_scheduled"))
            }

            var mode = plan.mode
            var optics = plan.optics
            var phase: DisplayPhase
            if !plan.target {
                phase = .idle
            } else if model.state == .auth {
                phase = .auth
            } else if model.state == .arming || model.state == .reconciling {
                phase = .guard
            } else {
                phase = reason == nil ? .verified : .fault
            }
            if plan.target {
                if !protected.contains(display.id) || isLit(display) {
                    // No cover, or lit for the prompt: nothing black can be claimed for it.
                    optics = .lit
                } else if reason != nil, plan.touchesHardware {
                    // The backend is not in effect. What is left is the cover.
                    mode = .overlay
                    optics = StrategyResolver.coverOptics(display.kind)
                } else if plan.ddcStandby, standby[display.id]?.phase != .sent {
                    // Standby was asked for but has not gone out yet.
                    optics = StrategyResolver.coverOptics(display.kind)
                    if phase == .verified { phase = .applying }
                }
            }
            return DisplayReport(
                id: display.id, name: display.name, kind: display.kind, target: plan.target, online: true,
                group: groups[display.id], phase: phase, mode: mode, optics: optics,
                capture: plan.target ? (capture[display.id] ?? .unknown) : .unknown,
                restore: owed ? .armed : .clean
            )
        } + Diagnostics.offlineReports(journal: ledger.committed, online: displays)

        let online = reports.filter(\.online)
        let coverage = Coverage.assess(online: online.map(\.id), protected: protected)
        let input: InputStatus = shield.isActive
            ? (PermissionProbe.secureInput ? .secure : .active)
            : .degraded
        let sessionLock = SystemSession.current()
        let watchdogAlive = isSupervised
        let ready = model.state == .active && request.scope == .all && coverage == .all && power.isHeld
            && input == .active && watchdogAlive && inventoryFailure == nil && !sessionLock.isLocked
            && !reports.contains { $0.restore == .pending || $0.capture == .fail || ($0.online && $0.optics == .lit) }

        if sessionLock.isLocked {
            checks.append(Check(key: "session.lock", result: .fail, reason: sessionLock.reasonToken))
        }
        checks.append(Check(key: "watchdog", result: watchdogAlive ? .pass : .fail,
                            reason: watchdogAlive ? "ok" : (helper == nil ? "helper_missing"
                                : (supervision.wasLost ? "lost_hardware_frozen" : "not_running_cover_only"))))
        checks.append(Check(key: "power", result: power.isHeld ? .pass : .fail,
                            reason: power.isHeld ? "display_and_system_sleep_prevented" : "assertion_missing"))
        checks.append(Check(key: "input.tap", result: shield.isActive ? .pass : .blocked,
                            reason: shield.location.map { "\($0.rawValue)_tap" } ?? (escapeFallback ? "esc_shortcut_fallback" : "unavailable")))
        // What actually reveals right now. Under Secure Event Input the tap may not see Esc or Command.
        let escapeWorks = shield.isActive || escapeFallback
        let secureBlocked = input == .secure
        checks.append(Check(key: "unlock", result: secureBlocked ? .unknown : (escapeWorks ? .pass : .fail),
                            reason: secureBlocked ? "secure_input_use_cli_off"
                                : (model.requireAuth ? "esc_then_owner_auth" : "single_esc")))
        checks.append(Check(key: "unlock.key", result: secureBlocked ? .unknown : (escapeWorks ? .pass : .fail),
                            reason: secureBlocked ? "secure_input_use_cli_off"
                                : (shield.isActive ? "event_tap" : (escapeFallback ? "esc_shortcut_fallback" : "esc_unavailable_use_shortcut_or_cli"))))
        checks.append(Check(key: "emergency", result: secureBlocked ? .unknown : (shield.isActive ? .pass : .na),
                            reason: secureBlocked ? "secure_input_use_cli_off"
                                : (shield.isActive ? "eight_command_presses" : "needs_input_tap_use_cli_off")))
        if model.state == .auth {
            checks.append(Check(key: "cursor", result: .na, reason: cursor.isHidden ? "hidden_off_prompt" : "shown_for_prompt"))
        } else if cursor.needsRehide {
            // Visible although the session wants it hidden. The hold timer keeps trying.
            checks.append(Check(key: "cursor", result: .fail, reason: "rehide_failed"))
        } else if cursor.staysVisible {
            checks.append(Check(key: "cursor", result: .fail, reason: "visible_again"))
        } else if let cursorFault {
            checks.append(Check(key: "cursor", result: cursorFault == "hide_failed" ? .fail : .unknown, reason: cursorFault))
        } else {
            checks.append(Check(key: "cursor", result: .pass, reason: "hidden"))
        }
        if let inventoryFailure { checks.append(Diagnostics.enumerationCheck(code: inventoryFailure)) }
        for (key, reason) in sessionFaults.sorted(by: { $0.key < $1.key }) {
            checks.append(Check(key: key, result: .fail, reason: reason))
        }

        return VeilResponse(
            op: op, exit: .ok, session: model.session, epoch: model.epoch, state: model.state,
            scope: request.scope.label, coverage: coverage, awake: power.isHeld, input: input, ready: ready,
            displays: reports, checks: checks
        )
    }
}
