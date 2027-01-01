import Foundation
import VeilCore
import VeilProtocol

private func armed(requireAuth: Bool = false, targets: Set<String> = ["a"], session: String = "s") -> SessionModel {
    var model = SessionModel()
    _ = model.handle(.arm(session: session, requireAuth: requireAuth, targets: targets))
    _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
    return model
}

private func journal(epoch: Int = 1) -> RecoveryJournal {
    RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: epoch, ownerPID: 100)
}

private func store() -> JournalStore {
    JournalStore(file: temporaryDirectory().appendingPathComponent("recovery.json"))
}

/// A store whose directory cannot exist, so every save fails.
private func brokenStore() throws -> JournalStore {
    let blocker = temporaryDirectory().appendingPathComponent("not-a-directory")
    try Data("x".utf8).write(to: blocker)
    return JournalStore(file: blocker.appendingPathComponent("recovery.json"))
}

private enum Twin {
    static func raw(cgID: UInt32, route: String?) -> RawDisplay {
        var display = Fixture.rawLCD
        display.cgID = cgID
        display.route = route
        return display
    }
}

let sessionGuardTests: [TestCase] = [
    ("a delayed action is void once its session ended, even while another one is armed", {
        var model = armed(session: "probe")
        let ticket = try model.ticket().unwrapped()
        try expect(model.honors(ticket))
        _ = model.handle(.reveal(.owner))
        try expect(!model.honors(ticket), "a restoring session still honoured the ticket")
        _ = model.handle(.restoreFinished(debtRemains: false))
        _ = model.handle(.arm(session: "next", requireAuth: false, targets: ["a"]))
        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
        try expect(!model.honors(ticket), "the old probe timer would reveal the new session")
        try expectEqual(model.state, .active)
        try expectEqual(SessionModel().ticket(), nil)
    }),
    ("an on during authentication is refused as busy before recovery is touched", {
        var model = armed(requireAuth: true)
        _ = model.handle(.reveal(.owner))
        try expectEqual(model.state, .auth)
        try expectEqual(model.admit(ArmRequest(), running: ArmRequest()), .busy)
        var arming = SessionModel()
        _ = arming.handle(.arm(session: "s", requireAuth: false, targets: ["a"]))
        try expectEqual(arming.admit(ArmRequest(), running: ArmRequest()), .busy)
        var restoring = armed()
        _ = restoring.handle(.reveal(.owner))
        try expectEqual(restoring.admit(ArmRequest(), running: ArmRequest()), .busy)
        try expectEqual(SessionModel().admit(ArmRequest(), running: ArmRequest()), .start)
    }),
    ("an on that asks for something else is refused, an equivalent one is not", {
        let model = armed()
        let running = ArmRequest(scope: .external, mode: .overlay)
        try expectEqual(model.admit(running, running: running), .alreadyRunning)
        try expectEqual(model.admit(ArmRequest(scope: .all, mode: .overlay), running: running), .incompatible("scope_differs"))
        try expectEqual(model.admit(ArmRequest(scope: .external, mode: .gamma), running: running), .incompatible("mode_differs"))
        var perDisplay = running
        perDisplay.modeFor = [Fixture.oled.id: .gamma]
        try expectEqual(model.admit(perDisplay, running: running), .incompatible("mode_differs"))
        var wantsAuth = running
        wantsAuth.requireAuth = true
        try expectEqual(model.admit(wantsAuth, running: running), .incompatible("require_auth_differs"))
        try expectEqual(armed(requireAuth: true).admit(wantsAuth, running: running), .alreadyRunning)
        // Leaving the flag out asks for nothing, so it matches a session that requires authentication.
        try expectEqual(armed(requireAuth: true).admit(running, running: running), .alreadyRunning)
    }),
    ("debt found or paid while idle moves between idle and pending", {
        var model = SessionModel()
        try expectEqual(model.handle(.debtChanged(remains: true)), [])
        try expectEqual(model.state, .pending)
        try expectEqual(model.handle(.debtChanged(remains: false)), [])
        try expectEqual(model.state, .idle)
        var veiled = armed()
        try expectEqual(veiled.handle(.debtChanged(remains: true)), [.ignoredStale])
        try expectEqual(veiled.state, .active)
    }),
]

let ledgerTests: [TestCase] = [
    ("hardware is permitted only for values that reached the disk", {
        var ledger = JournalLedger(store: store())
        try ledger.open(journal(), replacing: nil)
        try expect(!ledger.permitsKeyboard(id: 7) && !ledger.permitsBrightness(on: Fixture.builtIn))
        try expect(ledger.commit(epoch: 1) { $0.recordKeyboard(id: 7, brightness: 0.35) })
        try expect(ledger.permitsKeyboard(id: 7))
        try expect(!ledger.permitsKeyboard(id: 9), "keyboard 7 debt must not authorize writes to keyboard 9")
        try expectEqual(try ledger.store.load(), ledger.committed)

        // A reading outside 0...1 fails validation: nothing is saved and nothing is permitted.
        var ranged = JournalLedger(store: store())
        try ranged.open(journal(), replacing: nil)
        try expect(!ranged.commit(epoch: 1) { $0.recordKeyboard(id: 7, brightness: 1.5) })
        try expect(!ranged.permitsKeyboard(id: 7), "an unsaved keyboard baseline unlocked the backlight write")
        try expectEqual(try ranged.store.load()?.keyboard, nil)
    }),
    ("a failed save leaves a hot-plugged display and the keyboard untouched", {
        let working = store()
        var ledger = JournalLedger(store: working)
        try ledger.open(journal(), replacing: nil)
        try expect(ledger.commit(epoch: 1) { $0.recordBrightness(0.4, for: Fixture.builtIn) })
        // The disk goes away under the session.
        try FileManager.default.removeItem(at: working.file.deletingLastPathComponent())
        try Data("x".utf8).write(to: working.file.deletingLastPathComponent())
        let before = ledger.committed
        let table = GammaTable(red: [0, 1], green: [0, 1], blue: [0, 1])
        try expect(!ledger.commit(epoch: 2) {
            $0.recordGamma(table, for: Fixture.oled)
            $0.recordStandby(for: Fixture.lcd)
            $0.recordKeyboard(id: 7, brightness: 0.3)
        })
        try expectEqual(ledger.committed, before)
        try expect(!ledger.permitsGamma(on: Fixture.oled), "gamma was unlocked without a saved table")
        try expect(!ledger.permitsStandby(on: Fixture.lcd) && !ledger.permitsKeyboard(id: 7))
        try expect(ledger.permitsBrightness(on: Fixture.builtIn), "an earlier saved baseline was lost")

        var never = JournalLedger(store: try brokenStore())
        do {
            try never.open(journal(), replacing: nil)
            throw ExpectationFailure(message: "opened a journal that could not be written", line: #line)
        } catch is StorageError {} catch is CocoaError {}
        try expectEqual(never.committed, nil)
        try expect(!never.commit(epoch: 1) { $0.recordKeyboard(id: 7, brightness: 0.3) })
    }),
    ("debt moves into the next session's journal in one write", {
        let disk = store()
        var stale = journal(epoch: 3)
        stale.recordBrightness(0.41, for: Fixture.builtIn)
        stale.recordStandby(for: Fixture.oled)
        stale.recordKeyboard(id: 7, brightness: 0.35)
        stale = try disk.save(stale, expecting: nil)

        // Forgetting the debt is refused and the old record stays.
        try expectThrows(JournalError.droppedObligation(stale.session)) {
            try disk.adopt(journal(), replacing: stale.ownership)
        }
        try expectEqual(try disk.load(), stale)
        // So is adopting over a journal that changed since it was read.
        var fresh = journal()
        fresh.displays = stale.displays
        fresh.keyboard = stale.keyboard
        try expectThrows(JournalError.foreignSession(stale.session)) {
            try disk.adopt(fresh, replacing: JournalOwnership(session: stale.session, revision: stale.revision + 7))
        }
        try expectThrows(JournalError.foreignSession(stale.session)) { try disk.adopt(fresh, replacing: nil) }
        try expectEqual(try disk.load(), stale)

        var ledger = JournalLedger(store: disk)
        try ledger.open(fresh, replacing: stale.ownership)
        let onDisk = try disk.load().unwrapped()
        try expectEqual(onDisk.session, fresh.session)
        try expect(onDisk.carries(stale), "the carried debt is missing from the new journal")
        // The carried baseline is the original one: the new session may not overwrite it.
        try expect(ledger.commit(epoch: 2) { $0.recordBrightness(0.0, for: Fixture.builtIn) })
        try expectEqual(ledger.obligation(for: Fixture.builtIn)?.brightness, 0.41)
    }),
    ("a restorer that finishes late cannot clear or replace a newer journal", {
        let disk = store()
        var old = journal(epoch: 2)
        old.recordBrightness(0.5, for: Fixture.builtIn)
        old = try disk.save(old, expecting: nil)
        let seen = old.ownership

        // Meanwhile another process settles that journal and a new session starts.
        try expectEqual(try disk.settle(nil, expecting: seen), .cleared)
        var newer = journal()
        newer.recordBrightness(0.7, for: Fixture.builtIn)
        newer = try disk.save(newer, expecting: nil)

        try expectEqual(try disk.settle(nil, expecting: seen), .superseded)
        var leftover = old
        leftover.epoch += 1
        try expectEqual(try disk.settle(leftover, expecting: seen), .superseded)
        try expectEqual(try disk.load(), newer)
        try expect(!disk.isOwned(by: seen) && disk.isOwned(by: newer.ownership))

        // The same session after one more write is also not what the restorer read.
        let earlier = newer.ownership
        newer.epoch += 1
        newer = try disk.save(newer, expecting: earlier)
        try expectEqual(try disk.settle(nil, expecting: earlier), .superseded)
        var remaining = newer
        remaining.epoch += 1
        guard case .saved(let written) = try disk.settle(remaining, expecting: newer.ownership) else {
            throw ExpectationFailure(message: "the current owner could not settle", line: #line)
        }
        try expectEqual(try disk.settle(nil, expecting: written.ownership), .cleared)
        try expectEqual(try disk.load(), nil)
        try expect(FileManager.default.fileExists(atPath: disk.lockFile.path), "the lock file must outlive the journal")
    }),
    ("amending the journal strikes one debt and removes the file with the last", {
        let disk = store()
        var owed = journal()
        owed.recordStandby(for: Fixture.oled)
        owed.recordBrightness(0.4, for: Fixture.builtIn)
        owed = try disk.save(owed, expecting: nil)
        guard case .saved(let left) = try disk.amend(expecting: owed.ownership, { $0.clearStandby(fingerprint: Fixture.oled.fingerprint, route: nil) }) else {
            throw ExpectationFailure(message: "the amendment was not saved", line: #line)
        }
        try expectEqual(left.displays.count, 1)
        try expectEqual(left.epoch, owed.epoch + 1)
        try expectEqual(try disk.amend(expecting: left.ownership) { $0.displays = [] }, .cleared)
        try expectEqual(try disk.load(), nil)
    }),
    ("a brightness baseline within the tolerance of zero is still restored", {
        try expectEqual(RestoreDecision.decide(current: 0, owned: 0, baseline: 0.005), .restore)
        try expectEqual(RestoreDecision.decide(current: 0.005, owned: 0, baseline: 0.005), .alreadyRestored)
        try expectEqual(RestoreDecision.decide(current: 0.008, owned: 0, baseline: 0.005), .alreadyRestored)
        // A baseline of exactly zero has nothing to put back.
        try expectEqual(RestoreDecision.decide(current: 0, owned: 0, baseline: 0), .alreadyRestored)
        try expectEqual(RestoreDecision.decide(current: 0.5, owned: 0, baseline: 0.005), .conflict)
    }),
    ("the journal writer refuses what its reader would reject", {
        let ramp = (0..<GammaTable.maximumSamples).map { Float($0) / Float(GammaTable.maximumSamples - 1) }
        let table = GammaTable(red: ramp, green: ramp, blue: ramp)
        try expect(table.isValid)
        var large = journal()
        for ordinal in 0..<16 {
            var display = Fixture.lcd
            display.fingerprint.ordinal = ordinal
            large.recordGamma(table, for: display)
        }
        try expect(!large.fitsOnDisk)
        do {
            _ = try large.encoded()
            throw ExpectationFailure(message: "encoded a journal over the 1 MiB reader limit", line: #line)
        } catch JournalError.tooLarge(let bytes) {
            try expect(bytes > RecoveryJournal.maximumBytes)
        }
        let disk = store()
        try expect((try? disk.save(large, expecting: nil)) == nil)
        try expectEqual(try disk.load(), nil)
        // One table fits, and what was written can be read back.
        var small = journal()
        small.recordGamma(table, for: Fixture.lcd)
        small = try disk.save(small, expecting: nil)
        try expectEqual(try disk.load(), small)
    }),
]

let identityGuardTests: [TestCase] = [
    ("the port token comes from the display location path", {
        try expectEqual(DisplayRoute.token(fromLocation: "IOService:/AppleARM64/arm-io@10F00000/dispext0@70200000/AppleCLCD2"), "dispext0")
        try expectEqual(DisplayRoute.token(fromLocation: "IOService:/x/dispext12@1/y"), "dispext12")
        try expectEqual(DisplayRoute.token(fromLocation: "IOService:/x/disp0@1/y"), nil)
        try expectEqual(DisplayRoute.token(fromLocation: "IOService:/x/dispext@1"), nil)
    }),
    ("identical monitors keep their identity when one of them leaves", {
        var map = DisplayMap()
        let both = DisplayIdentityResolver.resolve([Twin.raw(cgID: 5, route: "dispext0"), Twin.raw(cgID: 8, route: "dispext1")], map: &map)
        try expectEqual(both.map(\.fingerprint.ordinal), [0, 1])
        try expectEqual(both.map(\.isAmbiguous), [false, false])
        let stayed = both[1]

        // Display 5 leaves. Display 8 must not inherit its identity, whatever number it has now.
        let alone = DisplayIdentityResolver.resolve([Twin.raw(cgID: 2, route: "dispext1")], map: &map)
        try expectEqual(alone[0].id, stayed.id)
        try expect(alone[0].id != both[0].id, "the remaining twin took the departed twin's identity")

        // A third identical monitor on a new port is a new identity, and the map survives a round trip.
        let file = temporaryDirectory().appendingPathComponent("display-map.json")
        try DisplayMapStore(file: file).save(map)
        var reloaded = DisplayMapStore(file: file).load()
        try expectEqual(reloaded, map)
        let third = DisplayIdentityResolver.resolve([Twin.raw(cgID: 3, route: "dispext2")], map: &reloaded)
        try expectEqual(third[0].fingerprint.ordinal, 2)
        try expectEqual(DisplayMapStore(file: file.appendingPathExtension("missing")).load(), DisplayMap())

        // A monitor that is the only one of its kind keeps its id when it moves to another port.
        var single = DisplayMap()
        var oled = Fixture.rawOLED
        oled.route = "dispext0"
        let first = DisplayIdentityResolver.resolve([oled], map: &single)[0].id
        oled.route = "dispext3"
        try expectEqual(DisplayIdentityResolver.resolve([oled], map: &single)[0].id, first)
    }),
    ("a twin that cannot be attributed is never restored on a guess", {
        var map = DisplayMap()
        let both = DisplayIdentityResolver.resolve([Twin.raw(cgID: 5, route: "dispext0"), Twin.raw(cgID: 8, route: "dispext1")], map: &map)
        var owed = journal()
        let table = GammaTable(red: [0, 1], green: [0, 1], blue: [0, 1])
        owed.recordBrightness(0.6, for: both[0])
        owed.recordGamma(table, for: both[0])
        try expectEqual(owed.displays[0].route, "dispext0")

        // The owed twin left; its sibling stays. Nothing is written to the sibling.
        let sibling = DisplayIdentityResolver.resolve([Twin.raw(cgID: 2, route: "dispext1")], map: &map)
        try expectEqual(RecoveryPlanner.actions(for: owed, online: sibling), [])
        let kept = RecoveryPlanner.settle(owed, completed: [], online: sibling)
        try expectEqual(kept.displays.first?.brightness, 0.6)
        try expectEqual(kept.displays.first?.pending, true)

        // Without ports the twins cannot be told apart: no action, and the debt, gamma included, is kept.
        let blind = DisplayIdentityResolver.resolve([Twin.raw(cgID: 5, route: nil), Twin.raw(cgID: 8, route: nil)])
        try expectEqual(RecoveryPlanner.actions(for: owed, online: blind), [])
        let untouched = RecoveryPlanner.settle(owed, completed: [], online: blind)
        try expectEqual(untouched.displays.first?.gamma, table)
        var unrecorded = journal()
        unrecorded.recordBrightness(0.5, for: blind[0])
        try expect(!unrecorded.hasObligations, "a baseline was taken for a display that cannot be restored safely")

        // A same-model monitor on another port is not the owner either, even with an equal fingerprint.
        var impostor = both[0]
        impostor.route = "dispext4"
        try expectEqual(RecoveryPlanner.actions(for: owed, online: [impostor]), [])
        // The owner back on its own port is restored.
        var returned = both[0]
        returned.cgID = 12
        try expectEqual(RecoveryPlanner.actions(for: owed, online: [returned]), [
            .gamma(cgID: 12, fingerprint: both[0].fingerprint, table: table),
            .brightness(cgID: 12, fingerprint: both[0].fingerprint, value: 0.6),
        ])
    }),
    ("a failed display query keeps covers and recovery debt", {
        var owed = journal()
        let table = GammaTable(red: [0, 1], green: [0, 1], blue: [0, 1])
        owed.recordGamma(table, for: Fixture.oled)
        owed.recordBrightness(0.41, for: Fixture.builtIn)
        let failed = InventoryReading.failed(code: 1001)
        try expectEqual(RecoveryPlanner.actions(for: owed, inventory: failed), [])
        try expectEqual(RecoveryPlanner.settle(owed, completed: [], inventory: failed), owed)
        // A successful but empty answer is a different thing: the displays really are gone.
        let empty = RecoveryPlanner.settle(owed, completed: [], inventory: .displays([]))
        try expectEqual(empty.displays.count, 1)
        try expectEqual(empty.displays.first?.gamma, nil)

        let plans = try StrategyResolver.resolve(ArmRequest(), displays: Fixture.four, capabilities: Fixture.fullCapabilities)
        let kept = failed.resolved(keeping: Fixture.four)
        try expectEqual(kept, Fixture.four)
        try expectEqual(CoverageRule.expectedCovers(displays: kept, plans: plans), [1, 4, 5, 6])
        try expectEqual(InventoryReading.displays([]).resolved(keeping: Fixture.four), [])
    }),
    ("a monitor that dropped off the display list in standby is woken through its port", {
        var oled = Fixture.oled
        oled.route = "dispext0"
        var owed = journal()
        owed.recordStandby(for: oled)
        let gone = [Fixture.builtIn]
        let actions = RecoveryPlanner.actions(for: owed, online: gone)
        try expectEqual(actions, [.ddcWake(cgID: nil, fingerprint: oled.fingerprint, route: "dispext0")])
        // The debt stays until the wake has succeeded.
        try expect(RecoveryPlanner.settle(owed, completed: [], online: gone).hasObligations)
        try expect(!RecoveryPlanner.settle(owed, completed: actions, online: gone).hasObligations)
        // Without a recorded port there is nothing to address, so the debt waits for the monitor to return.
        var routeless = journal()
        routeless.recordStandby(for: Fixture.oled)
        try expectEqual(RecoveryPlanner.actions(for: routeless, online: gone), [])
    }),
]

let policyGuardTests: [TestCase] = [
    ("a per-display auto shields that display from the global mode", {
        let plans = try StrategyResolver.resolve(
            ArmRequest(mode: .ddcStandby, modeFor: [Fixture.oled.id: .auto]),
            displays: Fixture.four, capabilities: Fixture.fullCapabilities
        )
        try expectEqual(plans[1].mode, .overlay)
        try expect(!plans[1].ddcStandby, "the auto override was sent to standby")
        try expectEqual(plans[2].mode, .ddcStandby)
        try expectEqual(try CLIParser.parse(["on", "--mode", "ddc-standby", "--mode-for", "\(Fixture.oled.id)=auto"]).command,
                        .on(ArmRequest(mode: .ddcStandby, modeFor: [Fixture.oled.id: .auto])))
    }),
    ("a dry probe of an empty desk or an empty selection is an error", {
        try expectThrows(StrategyError.emptyInventory) { _ = try StrategyResolver.probeTargets(.builtin, displays: []) }
        try expectThrows(StrategyError.emptyInventory) { _ = try StrategyResolver.probeTargets(.all, displays: []) }
        try expectThrows(StrategyError.noTargets) { _ = try StrategyResolver.probeTargets(.external, displays: [Fixture.builtIn]) }
        try expectThrows(StrategyError.unknownDisplay("d-0000000000000000")) {
            _ = try StrategyResolver.probeTargets(.id("d-0000000000000000"), displays: Fixture.four)
        }
        try expectEqual(try StrategyResolver.probeTargets(.builtin, displays: Fixture.four), [Fixture.builtIn.id])
    }),
    ("after a display change the scope is applied again and nothing outside it is veiled", {
        let request = ArmRequest(scope: .id(Fixture.oled.id))
        let before = try StrategyResolver.resolve(request, displays: Fixture.four, capabilities: Fixture.fullCapabilities)
        // The selected display leaves. The others were never asked for and stay uncovered.
        let without = Fixture.four.filter { $0.id != Fixture.oled.id }
        let during = StrategyResolver.reconcile(request, displays: without, capabilities: Fixture.fullCapabilities, previous: before)
        try expect(during.allSatisfy { !$0.target }, "an unrelated display was veiled")
        // It returns and is veiled again; the others still are not.
        let after = StrategyResolver.reconcile(request, displays: Fixture.four, capabilities: Fixture.fullCapabilities, previous: during)
        try expectEqual(after.map(\.target), [false, true, false, false])

        // A display that attaches under scope all is covered, and a veiled one keeps its fallback.
        var veiled = try StrategyResolver.resolve(ArmRequest(), displays: [Fixture.builtIn], capabilities: Fixture.fullCapabilities)
        veiled[0].fallbackReason = "kept"
        let grown = StrategyResolver.reconcile(ArmRequest(), displays: Fixture.four, capabilities: Fixture.fullCapabilities, previous: veiled)
        try expect(grown.allSatisfy(\.target))
        try expectEqual(grown[0].fallbackReason, "kept")

        // A display that starts mirroring a veiled one joins it: both sinks show the same picture.
        var mirror = Fixture.rawLCD
        mirror.mirrorsCGID = Fixture.rawOLED.cgID
        let mirrored = DisplayIdentityResolver.resolve([Fixture.rawBuiltIn, Fixture.rawOLED, mirror])
        try expectEqual(StrategyResolver.membership(.id(mirrored[1].id), displays: mirrored), [mirrored[1].id, mirrored[2].id])
    }),
    ("without a watchdog every plan is cover-only and says why", {
        let wanted = try StrategyResolver.resolve(
            ArmRequest(mode: .gamma, modeFor: [Fixture.lcd.id: .ddcStandby]),
            displays: Fixture.four, capabilities: Fixture.fullCapabilities
        )
        try expect(wanted.contains(where: \.touchesHardware))
        let safe = StrategyResolver.coverOnly(wanted, displays: Fixture.four, reason: "watchdog_unavailable")
        try expect(safe.allSatisfy { !$0.touchesHardware }, "a hardware backend survived without supervision")
        try expect(safe.allSatisfy { $0.target && $0.cover })
        try expectEqual(safe.map(\.mode), [.overlay, .overlay, .overlay, .overlay])
        try expectEqual(safe.map(\.optics), [.contentOnly, .black, .contentOnly, .unknown])
        try expectEqual(safe[0].fallbackReason, "watchdog_unavailable")
        try expectEqual(safe[3].fallbackReason, "mode_unsupported")
    }),
    ("coverage counts the covers that exist, not the ones that were asked for", {
        let plans = try StrategyResolver.resolve(ArmRequest(), displays: Fixture.four, capabilities: Fixture.fullCapabilities)
        let online = Fixture.four.map(\.id)
        let all = CoverageRule.protected(displays: Fixture.four, plans: plans, installed: [1, 4, 5, 6])
        try expectEqual(Coverage.assess(online: online, protected: all), .all)
        // One cover could not be fitted: the plan still targets the display, the report must not.
        let partial = CoverageRule.protected(displays: Fixture.four, plans: plans, installed: [1, 5, 6])
        try expect(!partial.contains(Fixture.oled.id))
        try expectEqual(Coverage.assess(online: online, protected: partial), .partial)
        try expectEqual(Coverage.assess(online: online, protected: CoverageRule.protected(displays: Fixture.four, plans: plans, installed: [])), .none)
        try expectEqual(Coverage.assess(online: [], protected: []), .unknown)

        // A mirror group is covered once, on its primary, and that protects every member.
        var mirror = Fixture.rawLCD
        mirror.mirrorsCGID = Fixture.rawOLED.cgID
        let displays = DisplayIdentityResolver.resolve([Fixture.rawOLED, mirror])
        let mirrored = try StrategyResolver.resolve(ArmRequest(), displays: displays, capabilities: [:])
        try expectEqual(CoverageRule.expectedCovers(displays: displays, plans: mirrored), [4])
        try expectEqual(CoverageRule.protected(displays: displays, plans: mirrored, installed: [4]).count, 2)
        try expectEqual(CoverageRule.protected(displays: displays, plans: mirrored, installed: [5]).count, 0)
    }),
    ("the prompt goes to the built-in display's surface, and every sink of it is lit", {
        try expectEqual(AuthSurface.select(Fixture.four)?.hostCGID, 1)
        try expectEqual(AuthSurface.select(Fixture.four)?.members.map(\.id), [Fixture.builtIn.id])
        // The built-in display mirrors an external one: the picture is drawn on the external's surface.
        var builtIn = Fixture.rawBuiltIn
        builtIn.mirrorsCGID = Fixture.rawOLED.cgID
        builtIn.isMain = false
        let mirrored = DisplayIdentityResolver.resolve([builtIn, Fixture.rawOLED, Fixture.rawLCD])
        let surface = try AuthSurface.select(mirrored).unwrapped()
        try expectEqual(surface.hostCGID, 4)
        try expectEqual(Set(surface.members.map(\.cgID)), [1, 4])
        // No built-in display: the main display's surface.
        var main = Fixture.rawLCD
        main.isMain = true
        let externals = DisplayIdentityResolver.resolve([Fixture.rawOLED, main])
        try expectEqual(AuthSurface.select(externals)?.hostCGID, 5)
        try expectEqual(AuthSurface.select([]), nil)
    }),
    ("releasing one Command key while the other is held is a release, not a press", {
        let command: UInt64 = 0x0010_0000
        let left: UInt64 = 0x08
        let right: UInt64 = 0x10
        var tracker = ModifierTracker()
        try expect(tracker.transition(keyCode: 55, rawFlags: command | left))
        try expect(tracker.transition(keyCode: 54, rawFlags: command | left | right))
        try expect(!tracker.transition(keyCode: 55, rawFlags: command | right), "a left release read as a press")
        try expect(!tracker.transition(keyCode: 54, rawFlags: 0))
        // A keyboard that reports no per-side bits is followed by remembering each key.
        var plain = ModifierTracker()
        try expect(plain.transition(keyCode: 55, rawFlags: command))
        try expect(plain.transition(keyCode: 54, rawFlags: command))
        try expect(!plain.transition(keyCode: 55, rawFlags: command))
        try expect(!plain.transition(keyCode: 54, rawFlags: 0))

        // Four presses and four overlapping releases must not add up to the emergency sequence.
        var policy = InputPolicy()
        func event(_ key: UInt16, _ flags: UInt64, _ time: TimeInterval) -> InputDecision {
            policy.decide(InputEvent(kind: .flagsChanged, keyCode: key, sourcePID: 0, timestamp: time, rawFlags: flags))
        }
        var time = 0.0
        for _ in 0..<2 {
            try expectEqual(event(55, command | left, time), .swallow)
            try expectEqual(event(54, command | left | right, time + 0.1), .swallow)
            try expectEqual(event(55, command | right, time + 0.2), .pass)
            try expectEqual(event(54, 0, time + 0.3), .pass)
            time += 0.4
        }
        for index in 0..<3 {
            try expectEqual(event(55, command | left, time + Double(index) * 0.2), .swallow)
            try expectEqual(event(55, 0, time + Double(index) * 0.2 + 0.1), .pass)
        }
        try expectEqual(event(55, command | left, time + 0.7), .emergency)
    }),
    ("the cursor lease follows what the system actually did, and shows the pointer for the prompt", {
        var failed = CursorLeaseCounter()
        try expect(failed.acquire())
        failed.confirmHide(false)
        try expect(!failed.isHeld && failed.hideCalls == 0, "a failed hide was recorded as hidden")
        try expect(!failed.release(), "a show was owed for a hide that never happened")
        try expect(failed.acquire(), "the next attempt must hide again")

        var lease = CursorLeaseCounter()
        try expect(lease.acquire())
        lease.confirmHide(true)
        try expect(lease.suspend(), "the prompt needs the pointer")
        try expect(!lease.suspend() && !lease.isHidden && lease.isHeld)
        try expect(lease.resume())
        lease.confirmResume(true)
        try expect(lease.isHidden)
        try expect(lease.suspend())
        // Revealed straight from the prompt: the pointer is already visible, so no second show.
        try expect(!lease.release())
        try expectEqual(lease.hideCalls, 2)
        try expectEqual(lease.showCalls, 2)
    }),
    ("the prompt's pointer is visible on the prompt's display only", {
        let builtIn = DisplayRect(x: 0, y: 0, width: 1512, height: 982)
        try expect(builtIn.contains(x: 0, y: 0) && builtIn.contains(x: 1511.9, y: 981.9))
        try expect(!builtIn.contains(x: 300, y: -1) && !builtIn.contains(x: 1512, y: 500) && !builtIn.contains(x: 5, y: 982))

        var lease = CursorLeaseCounter()
        try expectEqual(lease.promptAction(onPromptDisplay: true), .none)
        try expect(lease.acquire())
        lease.confirmHide(true)
        try expectEqual(lease.promptAction(onPromptDisplay: false), .none)
        try expectEqual(lease.promptAction(onPromptDisplay: true), .show)
        try expect(lease.suspend())
        try expectEqual(lease.promptAction(onPromptDisplay: true), .none)
        try expectEqual(lease.promptAction(onPromptDisplay: false), .hide)
        lease.confirmResume(false)
        try expectEqual(lease.promptAction(onPromptDisplay: false), .hide)
        lease.confirmResume(true)
        try expectEqual(lease.promptAction(onPromptDisplay: false), .none)
        // Revealed while the pointer was on another display: the one hide is still owed a show.
        try expect(lease.release())
        try expectEqual(lease.hideCalls, lease.showCalls)
    }),
    ("a pointer that turns visible again is hidden again and owes one show", {
        var lease = CursorLeaseCounter()
        try expect(!lease.mustRehide(seenVisible: true), "no session holds the pointer")
        try expect(lease.acquire())
        lease.confirmHide(true)
        try expect(!lease.mustRehide(seenVisible: false))
        for _ in 0..<3 {
            try expect(!lease.staysVisible)
            try expect(lease.mustRehide(seenVisible: true))
            try expect(lease.suspend())
            try expect(!lease.mustRehide(seenVisible: true), "the prompt shows it on purpose")
            lease.confirmResume(true)
        }
        try expect(lease.staysVisible)
        try expect(!lease.mustRehide(seenVisible: false))
        try expect(!lease.staysVisible)
        try expect(lease.release())
        try expectEqual(lease.hideCalls, lease.showCalls)
    }),
    ("a cancelled standby is never sent and is owed no wake", {
        var lane = StandbyLane()
        let ticket = lane.request()
        try expect(lane.maySend(ticket: ticket))
        lane.cancelPending()
        try expect(!lane.maySend(ticket: ticket), "standby would go out after the reveal")
        try expect(!lane.needsWake, "a monitor that was never touched would be woken")
        let next = lane.request()
        try expect(lane.maySend(ticket: next) && !lane.maySend(ticket: ticket))
        lane.didSend()
        try expect(lane.needsWake)
        lane.didWake()
        try expect(!lane.needsWake)
        // Standby is only sent to a monitor that says it is on.
        try expect(DDCPolicy.mayEnterStandby(from: .value(current: 1, maximum: 5)))
        try expect(!DDCPolicy.mayEnterStandby(from: .value(current: 4, maximum: 5)))
        try expect(!DDCPolicy.mayEnterStandby(from: .unsupported) && !DDCPolicy.mayEnterStandby(from: nil))
    }),
]

let protocolGuardTests: [TestCase] = [
    ("a message at the size limit is read, one byte more is refused", {
        var exact = LineAccumulator(limit: 8)
        try expectEqual(exact.feed(Array("abcd".utf8)), .needMore)
        try expectEqual(exact.feed(Array("efgh\nrest".utf8)), .line(Data("abcdefgh".utf8)))
        var over = LineAccumulator(limit: 8)
        try expectEqual(over.feed(Array("abcd".utf8)), .needMore)
        try expectEqual(over.feed(Array("efghi\n".utf8)), .overflow, line: #line)
        var unterminated = LineAccumulator(limit: 8)
        try expectEqual(unterminated.feed(Array("abcdefgh".utf8)), .needMore)
        try expectEqual(unterminated.feed(Array("i".utf8)), .overflow)
        var empty = LineAccumulator(limit: 8)
        try expectEqual(empty.feed(Array("\n".utf8)), .line(Data()))
    }),
    ("nested schema violations are reported: group ids, check ids and unknown check keys", {
        func document(_ edit: (inout [String: Any]) -> Void) throws -> [String] {
            let base = VeilResponse(
                op: .status, state: .idle,
                displays: [DisplayReport(id: "d-7ab2845107f2d061", name: "MPG272UX OLED", kind: .oled, target: false, online: true,
                                         group: "d-a381023c116dd041", phase: .idle, mode: .overlay, optics: .lit,
                                         capture: .unknown, restore: .clean)],
                checks: [Check(id: "d-7ab2845107f2d061", key: "backend.gamma", result: .pass, reason: "supported")]
            )
            var object = try JSONSerialization.jsonObject(with: base.jsonData()) as! [String: Any]
            edit(&object)
            return ResponseValidator.violations(in: try JSONSerialization.data(withJSONObject: object))
        }
        try expectEqual(try document { _ in }, [])
        var problems = try document { object in
            var displays = object["displays"] as! [[String: Any]]
            displays[0]["group"] = "left-monitor"
            object["displays"] = displays
        }
        try expect(problems.contains("display group left-monitor"), "\(problems)")
        problems = try document { object in
            var checks = object["checks"] as! [[String: Any]]
            checks[0]["id"] = "SERIAL-123"
            checks[0]["serial"] = "ABC"
            object["checks"] = checks
        }
        try expect(problems.contains("check id SERIAL-123"), "\(problems)")
        try expect(problems.contains("check unknown key serial"), "\(problems)")
        problems = try document { $0["checks"] = ["not an object"] }
        try expect(problems.contains("checks must hold objects"), "\(problems)")
        problems = try document { object in
            var checks = object["checks"] as! [[String: Any]]
            checks[0]["reason"] = "Has Spaces"
            object["checks"] = checks
        }
        try expect(problems.contains("check reason Has Spaces"), "\(problems)")
    }),
    ("help and version refuse --json with a usage error", {
        for arguments in [["--help", "--json"], ["help", "--json"], ["-h", "--json"], ["--version", "--json"], ["version", "--json"], ["--help", "--live"]] {
            do {
                _ = try CLIParser.parse(arguments)
                throw ExpectationFailure(message: "accepted \(arguments)", line: #line)
            } catch is CLIError {}
        }
        try expectEqual(try CLIParser.parse(["--help"]).command, .help)
        try expectEqual(try CLIParser.parse(["--version"]).command, .version)
        // The failure itself is a valid schema v1 document with exit 2.
        let failure = VeilResponse.failure(.invalid, .usage, "--json is not valid for --help")
        try expectEqual(ResponseValidator.violations(in: failure.jsonData()), [])
        try expectEqual(failure.exit.rawValue, 2)
    }),
    ("a second server does not take over a socket that still answers", {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true).appendingPathComponent("dv-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("control.sock")
        let first = IPCServer(socket: socket) { request, reply in reply(VeilResponse(op: request.op, message: "first")) }
        try first.start()
        defer { first.stop() }
        let intruder = IPCServer(socket: socket) { request, reply in reply(VeilResponse(op: request.op, message: "intruder")) }
        try expectThrows(IPCError.inUse) { try intruder.start() }
        // Stopping the server that never bound must not remove the first one's socket.
        intruder.stop()
        try expectEqual(try IPCClient.send(IPCRequest(op: .status), socket: socket, timeout: 2).message, "first")
    }),
    ("pending or unreadable recovery is never reported as idle success", {
        try expectEqual(RecoveryState.clean.exit, .ok)
        try expectEqual(RecoveryState.clean.sessionState, .idle)
        try expectEqual(RecoveryState.activeSession.exit, .ok)
        for state in [RecoveryState.pending, .unreadable] {
            try expectEqual(state.exit, .recoveryPending)
            try expectEqual(state.sessionState, .pending)
            try expectEqual(state.check.result, .fail)
        }
        try expect(ResponseValidator.isToken(RecoveryState.unreadable.check.reason))
        let response = VeilResponse.inactive(.off, recovery: .unreadable, epoch: 4)
        try expectEqual(response.exit.rawValue, 7)
        try expectEqual(response.state, .pending)
        try expectEqual(ResponseValidator.violations(in: response.jsonData()), [])
    }),
]
