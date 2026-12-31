import Foundation
import VeilCore
import VeilProtocol

private func armed(requireAuth: Bool = false, targets: Set<String> = ["a"], session: String = "s", isProbe: Bool = false) -> SessionModel {
    var model = SessionModel()
    _ = model.handle(.arm(session: session, requireAuth: requireAuth, targets: targets, isProbe: isProbe))
    _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
    return model
}

private func journal(epoch: Int = 1, ownerPID: Int32 = 100) -> RecoveryJournal {
    RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: epoch, ownerPID: ownerPID)
}

private func store() -> JournalStore {
    JournalStore(file: temporaryDirectory().appendingPathComponent("recovery.json"))
}

private func expectFails(_ what: String, line: UInt = #line, _ body: () throws -> Void) throws {
    do {
        try body()
    } catch {
        return
    }
    throw ExpectationFailure(message: "\(what) did not fail", line: line)
}

/// An identical pair of the LCD fixture: same vendor, model and serial.
private func twin(cgID: UInt32, route: String?) -> RawDisplay {
    var display = Fixture.rawLCD
    display.cgID = cgID
    display.route = route
    return display
}

private let ramp = GammaTable(red: [0, 1], green: [0, 1], blue: [0, 1])

let sessionOwnershipTests: [TestCase] = [
    ("a reveal queued for a session that has ended does not reveal the next one", {
        var model = armed(session: "first")
        try expect(model.owns(callbackFrom: "first"))
        try expect(!model.owns(callbackFrom: nil), "a callback without an origin was accepted")
        // The key press is queued, then the session ends and another one is armed before it is delivered.
        _ = model.handle(.reveal(.emergency))
        try expect(!model.owns(callbackFrom: "first"), "a restoring session still accepted its queued reveal")
        _ = model.handle(.restoreFinished(debtRemains: false))
        try expect(!model.owns(callbackFrom: "first"))
        _ = model.handle(.arm(session: "second", requireAuth: false, targets: ["a"]))
        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
        try expect(!model.owns(callbackFrom: "first"), "the queued reveal would end the replacement session")
        try expect(model.owns(callbackFrom: "second"))
        try expectEqual(model.state, .active)
    }),
    ("an ordinary on is refused while a live probe owns the session", {
        let probe = armed(isProbe: true)
        try expect(probe.isProbe)
        // The request matches the probe in every setting. Joining it would still end within two seconds.
        try expectEqual(probe.admit(ArmRequest(requireAuth: false), running: ArmRequest(requireAuth: false)), .probeInProgress)
        try expectEqual(probe.admit(ArmRequest(scope: .external), running: ArmRequest()), .probeInProgress)
        var reconciling = probe
        _ = reconciling.handle(.topologyChanged(targets: ["a", "b"]))
        try expectEqual(reconciling.admit(ArmRequest(), running: ArmRequest()), .probeInProgress)

        // An ordinary session still answers an equivalent request with itself.
        try expectEqual(armed().admit(ArmRequest(), running: ArmRequest()), .alreadyRunning)
        // Once the probe has ended the flag is gone and a new session starts normally.
        var ended = probe
        _ = ended.handle(.reveal(.emergency))
        _ = ended.handle(.restoreFinished(debtRemains: false))
        try expect(!ended.isProbe)
        try expectEqual(ended.admit(ArmRequest(), running: ArmRequest()), .start)
        _ = ended.handle(.arm(session: "next", requireAuth: false, targets: ["a"]))
        try expect(!ended.isProbe, "the next session inherited the probe flag")
    }),
    ("a monitor whose standby was rolled back stays out of standby for the whole session", {
        let request = ArmRequest(mode: .ddcStandby)
        let caps = Fixture.fullCapabilities
        var plans = try StrategyResolver.resolve(request, displays: Fixture.four, capabilities: caps)
        try expect(plans[1].ddcStandby && plans[2].ddcStandby)

        var model = armed(targets: Set(Fixture.four.map(\.id)))
        try expectEqual(model.handle(.standbyQuarantined(Fixture.oled.id)), [])
        try expectEqual(model.quarantinedStandbyIDs, [Fixture.oled.id])

        // Still connected: the plan it kept is replaced by the cover.
        let kept = StrategyResolver.reconcile(request, displays: Fixture.four, capabilities: caps, previous: plans,
                                              quarantined: model.quarantinedStandbyIDs)
        try expectEqual(kept[1].mode, .overlay)
        try expect(!kept[1].ddcStandby)
        try expectEqual(kept[1].fallbackReason, "standby_quarantined")
        try expect(kept[2].ddcStandby, "the other monitor lost its standby")

        // Standby drops it off the display list, so its plan is forgotten. The wake brings it back.
        let without = Fixture.four.filter { $0.id != Fixture.oled.id }
        plans = StrategyResolver.reconcile(request, displays: without, capabilities: caps, previous: plans,
                                           quarantined: model.quarantinedStandbyIDs)
        try expect(!plans.contains { $0.displayID == Fixture.oled.id })
        let unguarded = StrategyResolver.reconcile(request, displays: Fixture.four, capabilities: caps, previous: plans)
        try expect(unguarded[1].ddcStandby, "without the quarantine the monitor is not sent back to standby, so this test proves nothing")
        for _ in 0..<3 {
            plans = StrategyResolver.reconcile(request, displays: without, capabilities: caps, previous: plans,
                                               quarantined: model.quarantinedStandbyIDs)
            plans = StrategyResolver.reconcile(request, displays: Fixture.four, capabilities: caps, previous: plans,
                                               quarantined: model.quarantinedStandbyIDs)
            try expect(!plans[1].ddcStandby && !plans[1].touchesHardware, "a reconnect sent the monitor back to standby")
            try expect(plans[1].target && plans[1].cover)
        }

        // A standby is never requested for it either, and the next session starts clean.
        let conditions = StandbyGuard(session: "s", epoch: model.epoch, displayID: Fixture.oled.id, route: nil)
        let context = StandbyContext(session: "s", epoch: model.epoch, supervised: true, displays: Fixture.four,
                                     plans: try StrategyResolver.resolve(request, displays: Fixture.four, capabilities: caps),
                                     quarantined: model.quarantinedStandbyIDs)
        try expect(!conditions.permits(context))
        _ = model.handle(.reveal(.emergency))
        _ = model.handle(.restoreFinished(debtRemains: false))
        try expectEqual(model.quarantinedStandbyIDs, [])
        try expectEqual(model.handle(.standbyQuarantined(Fixture.oled.id)), [.ignoredStale])
    }),
]

let journalRevisionTests: [TestCase] = [
    ("a journal that cannot be read is neither taken for absent nor written over", {
        // Root reads through any mode, so the case cannot be staged for it.
        guard getuid() != 0 else { return }
        let disk = store()
        var owed = journal()
        owed.recordBrightness(0.41, for: Fixture.builtIn)
        owed.recordKeyboard(id: 7, brightness: 0.35)
        owed = try disk.save(owed, expecting: nil)
        let original = try Data(contentsOf: disk.file)
        try expectEqual(chmod(disk.file.path, 0), 0)
        defer { chmod(disk.file.path, 0o600) }

        try expectThrows(StorageError.unreadable("read recovery.json: 257")) { _ = try OwnerOnlyFile.read(disk.file) }
        try expectFails("load") { _ = try disk.load() }
        var fresh = journal()
        fresh.displays = owed.displays
        fresh.keyboard = owed.keyboard
        try expectFails("save without expectation") { try disk.save(journal(), expecting: nil) }
        try expectFails("save by the owner") { try disk.save(owed, expecting: owed.ownership) }
        try expectFails("adopt") { try disk.adopt(fresh, replacing: owed.ownership) }
        try expectFails("adopt over nothing") { try disk.adopt(journal(), replacing: nil) }
        try expectFails("settle") { _ = try disk.settle(nil, expecting: owed.ownership) }
        try expectFails("amend") { _ = try disk.amend(expecting: owed.ownership) { $0.keyboard = nil } }
        var ledger = JournalLedger(store: disk)
        try expectFails("ledger open") { try ledger.open(fresh, replacing: owed.ownership) }
        try expectEqual(ledger.committed, nil)
        try expect(!disk.isOwned(by: owed.ownership))

        try expectEqual(chmod(disk.file.path, 0o600), 0)
        try expectEqual(try Data(contentsOf: disk.file), original)
        try expectEqual(try disk.load(), owed)

        // A file that really is absent reads as nil, and removing it again is not an error.
        let absent = temporaryDirectory().appendingPathComponent("nothing.json")
        try expectEqual(try OwnerOnlyFile.read(absent), nil)
        try OwnerOnlyFile.remove(absent)
        try expectEqual(try JournalStore(file: absent).load(), nil)
        // A removal that fails for another reason is reported: here the target is a non-empty directory.
        let directory = temporaryDirectory()
        try Data("x".utf8).write(to: directory.appendingPathComponent("child"))
        try expectFails("remove") { try OwnerOnlyFile.remove(directory) }
    }),
    ("every write raises the revision, and a writer that read an older copy changes nothing", {
        let disk = store()
        var session = journal()
        session.recordBrightness(0.5, for: Fixture.builtIn)
        session = try disk.save(session, expecting: nil)
        try expectEqual(session.revision, 1)

        // A restorer reads the journal. The controller then records the keyboard under the same epoch.
        let restorerSaw = session.ownership
        var withKeyboard = session
        withKeyboard.recordKeyboard(id: 7, brightness: 0.35)
        withKeyboard = try disk.save(withKeyboard, expecting: session.ownership)
        try expectEqual(withKeyboard.epoch, session.epoch)
        try expectEqual(withKeyboard.revision, 2)

        // The restorer finishes from its older copy. Neither obligation may be dropped.
        try expectEqual(try disk.settle(nil, expecting: restorerSaw), .superseded)
        var stale = session
        stale.displays = []
        try expectEqual(try disk.settle(stale, expecting: restorerSaw), .superseded)
        try expectEqual(try disk.amend(expecting: restorerSaw) { $0.keyboard = nil }, .superseded)
        try expectThrows(JournalError.staleRevision(onDisk: 2, expected: 1)) { try disk.save(session, expecting: restorerSaw) }
        try expectThrows(JournalError.staleRevision(onDisk: 2, expected: 0)) { try disk.save(session, expecting: nil) }
        try expectEqual(try disk.load(), withKeyboard)
        try expect(!disk.isOwned(by: restorerSaw) && disk.isOwned(by: withKeyboard.ownership))

        // Amend and settle advance it too, and adoption continues from the old file's count.
        guard case .saved(let amended) = try disk.amend(expecting: withKeyboard.ownership, { $0.keyboard = nil }) else {
            throw ExpectationFailure(message: "the owner's amendment was refused", line: #line)
        }
        try expectEqual(amended.revision, 3)
        guard case .saved(let settled) = try disk.settle(amended, expecting: amended.ownership) else {
            throw ExpectationFailure(message: "the owner's settlement was refused", line: #line)
        }
        try expectEqual(settled.revision, 4)
        var next = journal()
        next.displays = settled.displays
        try expectEqual(try disk.adopt(next, replacing: settled.ownership).revision, 5)

        // A ledger whose file was changed behind its back saves nothing and permits nothing new.
        let other = store()
        var ledger = JournalLedger(store: other)
        try ledger.open(journal(), replacing: nil)
        let opened = try ledger.committed.unwrapped()
        var foreign = opened
        foreign.recordBrightness(0.2, for: Fixture.builtIn)
        try other.save(foreign, expecting: opened.ownership)
        try expect(!ledger.commit(epoch: 1) { $0.recordKeyboard(id: 7, brightness: 0.3) })
        try expectEqual(ledger.committed, opened)
        try expect(!ledger.permitsKeyboard(id: 7))
        // A journal whose file vanished is not silently recreated.
        try expectEqual(try other.settle(nil, expecting: try other.load().unwrapped().ownership), .cleared)
        try expectThrows(JournalError.staleRevision(onDisk: 0, expected: opened.revision)) { try other.save(opened, expecting: opened.ownership) }
    }),
    ("a journal written before revisions existed reads as revision 0", {
        var old = journal()
        old.recordBrightness(0.4, for: Fixture.builtIn)
        var object = try JSONSerialization.jsonObject(with: try old.encoded()) as! [String: Any]
        try expect(object["revision"] != nil && object["ownerPID"] != nil)
        object["revision"] = nil
        let decoded = try RecoveryJournal.decode(try JSONSerialization.data(withJSONObject: object))
        try expectEqual(decoded.revision, 0)
        try expectEqual(decoded.displays, old.displays)
        // The first write by a current build gives it a revision.
        let disk = store()
        try OwnerOnlyFile.write(try JSONSerialization.data(withJSONObject: object), to: disk.file)
        guard case .saved(let written) = try disk.amend(expecting: decoded.ownership, { $0.recordKeyboard(id: 7, brightness: 0.3) }) else {
            throw ExpectationFailure(message: "an old journal could not be amended", line: #line)
        }
        try expectEqual(written.revision, 1)
    }),
    ("off without the app leaves a journal alone while the app that owns it is alive", {
        let owned = journal(ownerPID: 4321)
        try expectEqual(StandaloneRestoreRule.decide(journal: owned, isLiveController: { $0 == 4321 }), .controllerAlive)
        // The owner is gone, or the pid now belongs to something that is not DeskVeil: restore only this snapshot.
        try expectEqual(StandaloneRestoreRule.decide(journal: owned, isLiveController: { _ in false }), .restore(owned))
        // No journal when checked: do not reload a journal written by a newly started controller.
        try expectEqual(StandaloneRestoreRule.decide(journal: nil, isLiveController: { _ in true }), .nothingToRestore)
        try expectEqual(StandaloneRestoreRule.decide(journal: nil, isLiveController: { _ in false }), .nothingToRestore)
    }),
    ("carried keyboard debt never authorizes writing to another keyboard", {
        var carried = journal()
        carried.recordKeyboard(id: 7, brightness: 0.4)
        var ledger = JournalLedger(store: store())
        try ledger.open(carried, replacing: nil)
        try expect(ledger.hasKeyboardObligation)
        try expect(ledger.permitsKeyboard(id: 7))
        try expect(!ledger.permitsKeyboard(id: 9), "keyboard 7 debt unlocked writes to keyboard 9")
        // Attempting to record keyboard 9 does not overwrite keyboard 7's baseline.
        try expect(ledger.commit(epoch: 1) { $0.recordKeyboard(id: 9, brightness: 0.8) })
        try expectEqual(ledger.committed?.keyboard, KeyboardObligation(keyboardID: 7, brightness: 0.4))
        try expect(!ledger.permitsKeyboard(id: 9))
    }),
    ("arming is refused once shutdown has begun", {
        var model = SessionModel()
        try expectEqual(model.admit(ArmRequest(), running: ArmRequest()), .start)
        model.beginShutdown()
        try expect(model.isTerminating)
        try expectEqual(model.admit(ArmRequest(), running: ArmRequest()), .busy)
        try expectEqual(model.handle(.arm(session: "s", requireAuth: false, targets: [Fixture.builtIn.id])), [.rejectedBusy])
        try expectEqual(model.state, .idle)
    }),
    ("a keyboard lookup that failed keeps the saved level owed", {
        let owed = KeyboardObligation(keyboardID: 7, brightness: 0.35)
        try expectEqual(KeyboardRestoreRule.decide(owed: owed, lookup: .found(id: 7, level: 0)), .restore)
        // Another keyboard, or a positive answer that there is none: the level has nowhere to go.
        try expectEqual(KeyboardRestoreRule.decide(owed: owed, lookup: .found(id: 9, level: 0.5)), .strikeOff)
        try expectEqual(KeyboardRestoreRule.decide(owed: owed, lookup: .noBacklightHardware), .strikeOff)
        for reason in ["client_class_missing", "client_methods_missing", "keyboard_list_unreadable"] {
            try expectEqual(KeyboardRestoreRule.decide(owed: owed, lookup: .unavailable(reason)), .keepPending)
            try expect(ResponseValidator.isToken(reason))
        }
        // A restore that could not even list the displays keeps the keyboard debt as well.
        var debt = journal()
        debt.recordKeyboard(id: 7, brightness: 0.35)
        try expectEqual(RecoveryPlanner.settle(debt, completed: [], inventory: .failed(code: 1)).keyboard, owed)
        try expectEqual(RecoveryPlanner.settle(debt, completed: [], online: Fixture.four).keyboard, owed)
    }),
]

let attributionTests: [TestCase] = [
    ("values recorded without a port never pass to an identical monitor that attaches on a port", {
        // The exact sequence: one monitor with no port, then a twin attaches on dispext1.
        var map = DisplayMap()
        let alone = DisplayIdentityResolver.resolve([twin(cgID: 5, route: nil)], map: &map)
        try expectEqual(alone[0].fingerprint.ordinal, 0)
        try expect(!alone[0].isAmbiguous && !alone[0].hasTwin)
        var owed = journal()
        owed.recordBrightness(0.6, for: alone[0])
        owed.recordGamma(ramp, for: alone[0])
        try expectEqual(owed.displays.first?.route, nil)
        try expectEqual(owed.displays.first?.fingerprint.ordinal, 0)

        let both = DisplayIdentityResolver.resolve([twin(cgID: 5, route: nil), twin(cgID: 8, route: "dispext1")], map: &map)
        try expect(both[0].isAmbiguous, "the monitor without a port must stay unattributable")
        try expect(!both[1].isAmbiguous && both[1].hasTwin)
        try expect(both[1].fingerprint.ordinal != 0, "the routed twin inherited ordinal 0")
        try expect(both[1].fingerprint != owed.displays[0].fingerprint)
        try expect(!owed.displays[0].belongs(to: both[0]) && !owed.displays[0].belongs(to: both[1]))
        try expectEqual(owed.displays[0].owner(in: both), nil)
        try expectEqual(RecoveryPlanner.actions(for: owed, online: both), [])
        let kept = RecoveryPlanner.settle(owed, completed: [], online: both)
        try expectEqual(kept.displays.first?.brightness, 0.6)
        try expectEqual(kept.displays.first?.gamma, ramp)
        try expectEqual(kept.displays.first?.pending, true)

        // The session's own permissions go through the same rule, so the hold timer writes to neither.
        var ledger = JournalLedger(store: store())
        try ledger.open(owed, replacing: nil)
        for display in both {
            try expect(!ledger.permitsBrightness(on: display) && !ledger.permitsGamma(on: display))
        }
        // No second baseline is taken for either twin while the first one's values are owed.
        try expect(ledger.commit(epoch: 1) { $0.recordBrightness(0.1, for: both[1]) })
        try expectEqual(ledger.obligation(for: both[1])?.brightness, 0.1)
        try expectEqual(ledger.committed?.displays.first { $0.route == nil }?.brightness, 0.6)

        // The monitor without a port leaves. The one that stays keeps its own identity and is still not owed.
        let stayed = DisplayIdentityResolver.resolve([twin(cgID: 2, route: "dispext1")], map: &map)
        try expectEqual(stayed[0].id, both[1].id)
        try expectEqual(RecoveryPlanner.actions(for: owed, online: stayed), [])
        try expect(RecoveryPlanner.settle(owed, completed: [], online: stayed).hasObligations)
        // It returns alone, still without a port: it may be either twin, so it is not written to.
        let back = DisplayIdentityResolver.resolve([twin(cgID: 3, route: nil)], map: &map)
        try expect(back[0].isAmbiguous, "a lone monitor with a known twin and no port was attributed")
        try expectEqual(RecoveryPlanner.actions(for: owed, online: back), [])
    }),
    ("a port the map already knows does not hand its ordinal's debt to the monitor on it", {
        // The map remembers dispext1 as ordinal 0 from an earlier day. Today a monitor with no port is alone
        // and resolves to the same ordinal, so its values and the routed twin share a fingerprint.
        var map = DisplayMap(routes: ["\(Fixture.rawLCD.vendor):\(Fixture.rawLCD.model):\(Fixture.rawLCD.serial)": ["dispext1": 0]])
        let alone = DisplayIdentityResolver.resolve([twin(cgID: 5, route: nil)], map: &map)
        var owed = journal()
        owed.recordBrightness(0.6, for: alone[0])
        try expect(owed.hasObligations)

        let both = DisplayIdentityResolver.resolve([twin(cgID: 5, route: nil), twin(cgID: 8, route: "dispext1")], map: &map)
        try expectEqual(both[1].fingerprint, owed.displays[0].fingerprint)
        try expect(!owed.displays[0].belongs(to: both[1]), "an equal fingerprint was enough to restore onto the routed twin")
        try expectEqual(RecoveryPlanner.actions(for: owed, online: both), [])
        var probe = owed
        probe.recordBrightness(0.1, for: both[1])
        try expectEqual(probe, owed)

        // The twin is remembered, so the routed monitor is still not the owner once it is alone again.
        try expect(map.twins.count == 1)
        let stayed = DisplayIdentityResolver.resolve([twin(cgID: 2, route: "dispext1")], map: &map)
        try expect(stayed[0].hasTwin)
        try expectEqual(RecoveryPlanner.actions(for: owed, online: stayed), [])
        // The map survives a round trip, and one written before twins were recorded still loads.
        let file = temporaryDirectory().appendingPathComponent("display-map.json")
        try DisplayMapStore(file: file).save(map)
        try expectEqual(DisplayMapStore(file: file).load(), map)
        try Data(#"{"version":1,"routes":{"1:2:3":{"dispext0":0}}}"#.utf8).write(to: file)
        try expectEqual(DisplayMapStore(file: file).load(), DisplayMap(routes: ["1:2:3": ["dispext0": 0]]))

        // A monitor that is the only one of its kind is unaffected: values taken without a port are restored.
        var single = DisplayMap()
        var oled = Fixture.rawOLED
        let before = DisplayIdentityResolver.resolve([oled], map: &single)[0]
        var debt = journal()
        debt.recordBrightness(0.3, for: before)
        oled.route = "dispext2"
        oled.cgID = 9
        let after = DisplayIdentityResolver.resolve([oled], map: &single)
        try expectEqual(RecoveryPlanner.actions(for: debt, online: after), [.brightness(cgID: 9, fingerprint: before.fingerprint, value: 0.3)])
    }),
    ("a monitor is not woken through its port while another monitor sits on that port", {
        var oled = Fixture.oled
        oled.route = "dispext0"
        var owed = journal()
        owed.recordStandby(for: oled)
        // Monitor A went to standby on dispext0 and was unplugged. Monitor B, another model, is on that port.
        var replacement = Fixture.lcd
        replacement.route = "dispext0"
        let online = [Fixture.builtIn, replacement]
        try expect(owed.displays[0].hasDeparted(from: online))
        try expect(owed.displays[0].portTakenByAnother(in: online))
        try expect(!RecoveryPlanner.mayWakeByPort(owed.displays[0], online: online))
        try expectEqual(RecoveryPlanner.actions(for: owed, online: online), [])
        let kept = RecoveryPlanner.settle(owed, completed: [], online: online)
        try expectEqual(kept.displays.first?.ddcStandby, true)
        try expectEqual(kept.displays.first?.pending, true)

        // B on another port leaves A's port free: the wake by port goes ahead.
        replacement.route = "dispext1"
        try expectEqual(RecoveryPlanner.actions(for: owed, online: [Fixture.builtIn, replacement]),
                        [.ddcWake(cgID: nil, fingerprint: oled.fingerprint, route: "dispext0")])
        // A itself on its port is woken by display ID, and its own presence does not count as an occupant.
        var returned = oled
        returned.cgID = 12
        try expect(!owed.displays[0].portTakenByAnother(in: [returned]))
        try expectEqual(RecoveryPlanner.actions(for: owed, online: [returned]),
                        [.ddcWake(cgID: 12, fingerprint: oled.fingerprint, route: "dispext0")])
    }),
]

let standbyTests: [TestCase] = [
    ("a standby whose write is on the wire is owed a wake, a prepared one is not", {
        var lane = StandbyLane()
        let ticket = lane.request()
        try expect(!lane.needsWake)
        // The bytes are handed to the bus. A reveal arriving now must find this monitor among those to wake.
        try expect(lane.beginSend(ticket: ticket))
        try expect(lane.needsWake, "a reveal during the write would leave the monitor in standby")
        lane.cancelPending()
        try expect(lane.needsWake, "cancelling pending requests forgot the write that already started")
        lane.didSend()
        try expect(lane.needsWake)
        lane.didWake()
        try expect(!lane.needsWake)

        // A ticket voided by a reveal cannot start a write, so nothing is owed for it.
        var cancelled = StandbyLane()
        let stale = cancelled.request()
        cancelled.cancelPending()
        try expect(!cancelled.beginSend(ticket: stale))
        try expect(!cancelled.needsWake)
    }),
    ("cancelling a standby that was only being prepared owes no wake", {
        try expect(!StandbyPhase.preparing.owesWake, "authentication would power on a monitor nothing was sent to")
        try expect(StandbyPhase.sending.owesWake && StandbyPhase.sent.owesWake)
    }),
    ("a standby is sent only if session, layout, port, plan and watchdog are still what they were", {
        let request = ArmRequest(scope: .all, modeFor: [Fixture.oled.id: .ddcStandby])
        let plans = try StrategyResolver.resolve(request, displays: Fixture.four, capabilities: Fixture.fullCapabilities)
        var oled = Fixture.oled
        oled.route = "dispext0"
        let displays = [Fixture.builtIn, oled, Fixture.lcd, Fixture.unknown]
        let conditions = StandbyGuard(session: "s", epoch: 3, displayID: oled.id, route: "dispext0")
        let good = StandbyContext(session: "s", epoch: 3, supervised: true, displays: displays, plans: plans)
        try expect(conditions.permits(good))

        func changed(_ edit: (inout StandbyContext) -> Void) -> Bool {
            var context = good
            edit(&context)
            return conditions.permits(context)
        }
        try expect(!changed { $0.session = "other" }, "another session")
        try expect(!changed { $0.session = nil }, "no session")
        try expect(!changed { $0.epoch = 4 }, "the layout changed")
        try expect(!changed { $0.supervised = false }, "the watchdog is gone")
        try expect(!changed { $0.displays[1].route = "dispext1" }, "the monitor is on another port")
        try expect(!changed { $0.displays[1].route = nil }, "the port is unknown")
        try expect(!changed { $0.displays[1].isAmbiguous = true }, "the monitor cannot be told from a twin")
        try expect(!changed { $0.displays.remove(at: 1) }, "the monitor left")
        try expect(!changed { $0.plans.remove(at: 1) }, "the plan is gone")
        try expect(!changed { $0.quarantined = [oled.id] }, "the monitor is quarantined")

        // The display joined a mirror group, was prepared, then left the scope while staying connected.
        let narrowed = StrategyResolver.reconcile(ArmRequest(scope: .builtin), displays: displays,
                                                  capabilities: Fixture.fullCapabilities, previous: [])
        try expect(!changed { $0.plans = narrowed }, "an untargeted display was sent to standby")
        let covered = StrategyResolver.coverOnly(plans, displays: displays, reason: "watchdog_unavailable")
        try expect(!changed { $0.plans = covered }, "a cover-only plan was sent to standby")
        try expect(!StandbyGuard(session: "s", epoch: 3, displayID: Fixture.lcd.id, route: nil).permits(good),
                   "a display whose plan never asked for standby")
    }),
    ("losing the watchdog stops hardware writes until another one runs", {
        var supervision = Supervision()
        try expect(!supervision.permitsHardware, "hardware was permitted before any watchdog reported ready")
        try expect(!supervision.shouldRetry(at: 100), "a session that never had a watchdog started retrying")
        supervision.established()
        try expect(supervision.permitsHardware)

        try expect(supervision.lost(at: 100))
        try expect(!supervision.lost(at: 101), "the loss was reported twice")
        try expect(!supervision.permitsHardware && supervision.wasLost)
        // The retries are spaced and bounded.
        try expect(!supervision.shouldRetry(at: 105))
        var attempts = 0
        var time = 100.0
        while time < 1000 {
            if supervision.shouldRetry(at: time) { attempts += 1 }
            time += 1
        }
        try expectEqual(attempts, Supervision.maximumRetries)
        try expect(!supervision.permitsHardware)

        supervision.established()
        try expect(supervision.permitsHardware && !supervision.wasLost)
        supervision.ended()
        try expectEqual(supervision, Supervision())
    }),
]

let authenticationTests: [TestCase] = [
    ("the prompt host clears one window's rectangle and never the space between two", {
        let display = DisplayRect(x: 0, y: 0, width: 1512, height: 982)
        let prompt = DisplayRect(x: 500, y: 300, width: 420, height: 260)
        try expectEqual(PromptCutout.select(candidates: [prompt], display: display), prompt)
        // Two windows far apart: their bounding box would uncover the desktop between them.
        let second = DisplayRect(x: 40, y: 700, width: 300, height: 200)
        try expectEqual(PromptCutout.select(candidates: [prompt, second], display: display), nil)
        try expectEqual(PromptCutout.select(candidates: [], display: display), nil)
        // Small helper windows of the same process do not count.
        let sliver = DisplayRect(x: 0, y: 0, width: 40, height: 12)
        try expectEqual(PromptCutout.select(candidates: [sliver, prompt], display: display), prompt)
        try expectEqual(PromptCutout.select(candidates: [sliver], display: display), nil)
        // A window that is not wholly on the host's display, also after the display shrank.
        try expectEqual(PromptCutout.select(candidates: [DisplayRect(x: 1400, y: 300, width: 420, height: 260)], display: display), nil)
        try expectEqual(PromptCutout.select(candidates: [DisplayRect(x: 2000, y: 300, width: 420, height: 260)], display: display), nil)
        try expectEqual(PromptCutout.select(candidates: [prompt], display: DisplayRect(x: 0, y: 0, width: 800, height: 500)), nil)
        // An external display left of the main one has negative coordinates.
        let left = DisplayRect(x: -1920, y: -200, width: 1920, height: 1080)
        let onLeft = DisplayRect(x: -1200, y: 100, width: 420, height: 260)
        try expectEqual(PromptCutout.select(candidates: [onLeft], display: left), onLeft)
        try expectEqual(PromptCutout.select(candidates: [onLeft], display: display), nil)
    }),
    ("physical keys stay blocked until the prompt itself is on screen", {
        var policy = InputPolicy()
        policy.phase = .awaitingPrompt
        func key(_ code: UInt16, pid: Int64 = 0) -> InputEvent { InputEvent(kind: .keyDown, keyCode: code, sourcePID: pid) }
        try expectEqual(policy.decide(key(0)), .swallow)
        try expectEqual(policy.decide(InputEvent(kind: .pointer, sourcePID: 0)), .swallow)
        // Esc started this authentication. A second one must not queue another reveal.
        try expectEqual(policy.decide(key(InputPolicy.escapeKeyCode)), .swallow)
        // Agents keep working, and a held modifier is still seen going up.
        try expectEqual(policy.decide(key(0, pid: 4242)), .pass)
        try expectEqual(policy.decide(InputEvent(kind: .flagsChanged, keyCode: 56, sourcePID: 0, modifierDown: false)), .pass)
        // The emergency sequence still works.
        var decision = InputDecision.swallow
        for index in 0..<8 {
            decision = policy.decide(InputEvent(kind: .flagsChanged, keyCode: 55, sourcePID: 0, modifierDown: true, timestamp: Double(index) * 0.2))
        }
        try expectEqual(decision, .emergency)

        policy.phase = .authenticating
        try expectEqual(policy.decide(key(0)), .pass)
        policy.phase = .shielding
        try expectEqual(policy.decide(key(InputPolicy.escapeKeyCode)), .unlock)
    }),
    ("the prompt only goes to a surface that is being drawn", {
        // The built-in display is connected but inactive, as with the lid closed.
        var lid = Fixture.rawBuiltIn
        lid.isActive = false
        lid.isMain = false
        var main = Fixture.rawOLED
        main.isMain = true
        let clamshell = DisplayIdentityResolver.resolve([lid, main, Fixture.rawLCD])
        let surface = try AuthSurface.select(clamshell).unwrapped()
        try expectEqual(surface.hostCGID, 4)
        try expect(!surface.members.contains(where: \.isBuiltIn), "the prompt was sent to a display that draws nothing")

        var offline = Fixture.rawOLED
        offline.isOnline = false
        try expectEqual(AuthSurface.select(DisplayIdentityResolver.resolve([lid, offline])), nil)
        // An inactive mirror root rules its whole surface out, even with an active member.
        var root = Fixture.rawOLED
        root.isActive = false
        var mirror = Fixture.rawLCD
        mirror.mirrorsCGID = root.cgID
        try expectEqual(AuthSurface.select(DisplayIdentityResolver.resolve([root, mirror])), nil)
        try expectEqual(AuthSurface.select(Fixture.four)?.hostCGID, 1)
    }),
    ("the owner is asked only after every sink of the prompt's surface has its light back", {
        try expectEqual(AuthPreparation().verdict, .ready)

        var lit = AuthPreparation()
        lit.record("brightness", succeeded: true)
        lit.record("gamma", succeeded: true)
        lit.awaitWake("monitor")
        try expectEqual(lit.verdict, .waiting)
        lit.wakeFinished("unrelated", succeeded: false)
        try expectEqual(lit.verdict, .waiting)
        lit.wakeFinished("monitor", succeeded: true)
        try expectEqual(lit.verdict, .ready)

        var dark = AuthPreparation()
        dark.record("brightness", succeeded: false)
        dark.record("gamma", succeeded: false)
        try expectEqual(dark.verdict, .failed("brightness_restore_failed"))
        var table = AuthPreparation()
        table.record("gamma", succeeded: false)
        try expectEqual(table.verdict, .failed("gamma_restore_failed"))

        var asleep = AuthPreparation()
        asleep.awaitWake("monitor")
        asleep.wakeFinished("monitor", succeeded: false)
        try expectEqual(asleep.verdict, .failed("ddc_wake_failed"))
        var silent = AuthPreparation()
        silent.awaitWake("monitor")
        silent.timedOut()
        try expectEqual(silent.verdict, .failed("ddc_wake_timeout"))
        var prompt = AuthPreparation()
        prompt.timedOut()
        try expectEqual(prompt.verdict, .ready)
        for reason in ["brightness_restore_failed", "gamma_restore_failed", "ddc_wake_failed", "ddc_wake_timeout"] {
            try expect(ResponseValidator.isToken(reason))
        }
    }),
]

let reportingTests: [TestCase] = [
    ("identifiers are ASCII lowercase hex, and a null message is refused", {
        try expect(HexText.isLowercaseHex("0123456789abcdef"))
        try expect(!HexText.isLowercaseHex("0123456789ABCDEF"))
        // Fullwidth digits and letters are hex digits to `Character.isHexDigit`, but not to schema v1.
        let fullwidth = "\u{FF10}\u{FF11}\u{FF41}\u{FF42}"
        try expect(fullwidth.allSatisfy(\.isHexDigit), "the fixture no longer exercises the difference")
        try expect(!HexText.isLowercaseHex(fullwidth))
        let wideID = "d-" + String(repeating: "\u{FF11}", count: 16)
        try expectEqual(wideID.count, 18)
        try expect(!VeilScope.isDisplayID(wideID))
        try expectEqual(VeilScope(argument: wideID), nil)
        try expect(VeilScope.isDisplayID("d-7ab2845107f2d061"))
        var wideSession = journal()
        wideSession.session = String(repeating: "\u{FF41}", count: 32)
        try expectThrows(JournalError.malformed("session")) { try wideSession.validate() }

        func document(_ edit: (inout [String: Any]) -> Void) throws -> [String] {
            let base = VeilResponse(op: .status, session: RecoveryJournal.newSessionID(), state: .idle, message: "A sentence.")
            var object = try JSONSerialization.jsonObject(with: base.jsonData()) as! [String: Any]
            edit(&object)
            return ResponseValidator.violations(in: try JSONSerialization.data(withJSONObject: object))
        }
        try expectEqual(try document { _ in }, [])
        try expectEqual(try document { $0["message"] = nil }, [])
        try expect(try document { $0["message"] = NSNull() }.contains("message must be a string"))
        try expect(try document { $0["message"] = 7 }.contains("message must be a string"))
        try expect(try document { $0["session"] = String(repeating: "\u{FF11}", count: 32) }
            .contains("session must be 32 lowercase hex digits"))
        try expect(try document { $0["scope"] = wideID }.contains("scope \(wideID)"))
    }),
    ("an off answers for the session it ended, not for one that started since", {
        // Two monitors are being woken when the answer is deferred.
        var outcome = OffOutcome(session: "ended", wakes: ["a", "b"], otherDebt: false)
        try expect(!outcome.isSettled)
        try expectEqual(outcome.recovery, .pending)
        outcome.wakeFinished("a", succeeded: true)
        outcome.wakeFinished("unrelated", succeeded: false)
        try expect(!outcome.isSettled)
        outcome.wakeFinished("b", succeeded: true)
        try expect(outcome.isSettled)
        try expectEqual(outcome.recovery, .clean)
        try expectEqual(outcome.session, "ended")
        // Built from the outcome alone, the answer is idle and clean whatever is armed by now.
        let answer = VeilResponse.inactive(.off, recovery: outcome.recovery, epoch: 9)
        try expectEqual(answer.state, .idle)
        try expectEqual(answer.session, nil)
        try expectEqual(answer.exit, .ok)
        try expectEqual(ResponseValidator.violations(in: answer.jsonData()), [])

        var failed = OffOutcome(session: "ended", wakes: ["a"], otherDebt: false)
        failed.wakeFinished("a", succeeded: false)
        try expect(failed.isSettled)
        try expectEqual(failed.recovery.exit.rawValue, 7)
        // A wake that never answered, and debt unrelated to the wakes, both stay owed.
        try expectEqual(OffOutcome(session: nil, wakes: ["a"], otherDebt: false).recovery, .pending)
        var other = OffOutcome(session: "ended", wakes: ["a"], otherDebt: true)
        other.wakeFinished("a", succeeded: true)
        try expectEqual(other.recovery, .pending)
    }),
    ("a show or a re-hide the system refused is remembered and tried again", {
        // The pointer could not be hidden again after the prompt.
        var lease = CursorLeaseCounter()
        try expect(lease.acquire())
        lease.confirmHide(true)
        try expect(lease.suspend())
        lease.confirmSuspend(true)
        try expect(lease.resume())
        lease.confirmResume(false)
        try expect(lease.needsRehide && lease.rehideFailed && !lease.isHidden)
        try expect(lease.resume(), "the failed re-hide is not offered again")
        lease.confirmResume(true)
        try expect(lease.isHidden && !lease.needsRehide && !lease.rehideFailed)
        try expectEqual(lease.hideCalls, 2)

        // The show for the prompt failed: the pointer is still hidden and the lease says so.
        try expect(lease.suspend())
        lease.confirmSuspend(false)
        try expect(lease.isHidden && !lease.isSuspended)
        try expectEqual(lease.showCalls, 1)

        // The show at the end of the session failed: it stays owed.
        try expect(lease.release())
        lease.confirmRelease(false)
        try expect(lease.owesShow && lease.isHidden && !lease.isHeld)
        try expectEqual(lease.showCalls, 1)
        lease.confirmOwedShow(false)
        try expect(lease.owesShow)
        // A new session inherits the hide that is still in effect, and does not hide twice.
        var inherited = lease
        try expect(!inherited.acquire(), "a second hide would need two shows to undo")
        try expect(inherited.isHeld && !inherited.owesShow && inherited.isHidden)
        try expect(inherited.release())
        inherited.confirmRelease(true)
        try expect(!inherited.isHidden)
        // Or the retry goes through and nothing is owed.
        lease.confirmOwedShow(true)
        try expect(!lease.owesShow && !lease.isHidden)
        try expectEqual(lease.showCalls, 2)
        try expectEqual(lease.hideCalls, lease.showCalls)
    }),
]

let lockScreenSafetyTests: [TestCase] = [
    ("system session lock state parses locked, off-console, unlocked and unavailable dictionaries", {
        try expectEqual(SystemSessionState.parse(screenLocked: true, onConsole: true), .screenLocked)
        try expectEqual(SystemSessionState.parse(screenLocked: true, onConsole: nil), .screenLocked)
        try expectEqual(SystemSessionState.parse(screenLocked: false, onConsole: false), .offConsole)
        try expectEqual(SystemSessionState.parse(screenLocked: nil, onConsole: false), .offConsole)
        try expectEqual(SystemSessionState.parse(screenLocked: false, onConsole: true), .unlocked)
        try expectEqual(SystemSessionState.parse(screenLocked: nil, onConsole: true), .unlocked)
        try expectEqual(SystemSessionState.parse(screenLocked: nil, onConsole: nil), .unknown)
        try expect(SystemSessionState.screenLocked.isLocked)
        try expect(SystemSessionState.offConsole.isLocked)
        try expect(!SystemSessionState.unlocked.isLocked)
        try expect(!SystemSessionState.unknown.isLocked)
        try expect(ResponseValidator.isToken(SystemSessionState.screenLocked.reasonToken))
        try expect(ResponseValidator.isToken(SystemSessionState.offConsole.reasonToken))
        try expect(ResponseValidator.isToken(SystemSessionState.unlocked.reasonToken))
        try expect(ResponseValidator.isToken(SystemSessionState.unknown.reasonToken))
    }),
    ("the toggle shortcut is only checked or changed between sessions", {
        var session = armed(requireAuth: true)
        try expect(!ShortcutCheckRule.permits(session.state))
        _ = session.handle(.reveal(.owner))
        try expectEqual(session.state, .auth)
        try expect(!ShortcutCheckRule.permits(session.state))
        _ = session.handle(.authSucceeded)
        try expectEqual(session.state, .restoring)
        try expect(!ShortcutCheckRule.permits(session.state), "a restore still counts as the session")
        _ = session.handle(.restoreFinished(debtRemains: true))
        try expectEqual(session.state, .pending)
        try expect(ShortcutCheckRule.permits(session.state))
        try expect(ShortcutCheckRule.permits(.idle))
    }),
    ("a locked or off-console session refuses arming and auto-reveals across every armed state", {
        try expect(SessionLockRule.blocksArm(state: .screenLocked))
        try expect(SessionLockRule.blocksArm(state: .offConsole))
        try expect(!SessionLockRule.blocksArm(state: .unlocked))
        try expect(!SessionLockRule.blocksArm(state: .unknown))

        for trigger in [LockInterruptTrigger.screenLocked, .sessionResigned, .screensSlept, .sessionStateLocked] {
            try expect(SessionLockRule.shouldAutoReveal(isArmed: true, trigger: trigger))
            try expect(!SessionLockRule.shouldAutoReveal(isArmed: false, trigger: trigger))
        }

        // Auto-reveal uses the emergency path so macOS's own lock screen never triggers a second Touch ID prompt.
        for requireAuth in [false, true] {
            var active = armed(requireAuth: requireAuth)
            try expectEqual(active.handle(.reveal(.emergency)), [.beginRestore])
            try expectEqual(active.state, .restoring)
            _ = active.handle(.restoreFinished(debtRemains: false))
            try expectEqual(active.state, .idle)

            if requireAuth {
                var inAuth = armed(requireAuth: true)
                try expectEqual(inAuth.handle(.reveal(.owner)), [.beginAuth])
                try expectEqual(inAuth.state, .auth)
                try expectEqual(inAuth.handle(.reveal(.emergency)), [.beginRestore])
                try expectEqual(inAuth.state, .restoring)
            }
        }
    }),
    ("a brightness restore that reads back stuck at zero stays pending instead of clearing the journal", {
        try expect(!BrightnessRestoreVerification.confirmed(baseline: 0.65, readBack: 0.0))
        try expect(!BrightnessRestoreVerification.confirmed(baseline: 0.65, readBack: 0.004))
        try expect(BrightnessRestoreVerification.confirmed(baseline: 0.65, readBack: 0.65))
        try expect(BrightnessRestoreVerification.confirmed(baseline: 0.65, readBack: 0.42))
        // Missing readback trusts the write return code; near-zero baseline cannot be distinguished from 0.
        try expect(BrightnessRestoreVerification.confirmed(baseline: 0.65, readBack: nil))
        try expect(BrightnessRestoreVerification.confirmed(baseline: 0.01, readBack: 0.0))
    }),
    ("the preferred CLI install location picks writable PATH directories before ~/.local/bin", {
        let home = URL(fileURLWithPath: "/home/owner")
        try expectEqual(
            CommandLineLink.preferredInstallLocation(home: home, isWritableDir: { $0 == "/usr/local/bin" }).path,
            "/usr/local/bin/desk-veil"
        )
        try expectEqual(
            CommandLineLink.preferredInstallLocation(home: home, isWritableDir: { $0 == "/opt/homebrew/bin" }).path,
            "/opt/homebrew/bin/desk-veil"
        )
        try expectEqual(
            CommandLineLink.preferredInstallLocation(home: home, isWritableDir: { _ in false }).path,
            "/home/owner/.local/bin/desk-veil"
        )
    }),
]
