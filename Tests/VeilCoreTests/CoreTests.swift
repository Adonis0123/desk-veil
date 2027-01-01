import Foundation
import VeilCore

let identityTests: [TestCase] = [
    ("display ids are stable, opaque and never contain the serial", {
        let first = Fixture.oled.id
        let again = DisplayIdentityResolver.resolve([Fixture.rawOLED])[0].id
        try expectEqual(first, again)
        try expect(VeilScope.isDisplayID(first), "id \(first) does not match d-<16 hex>")
        try expectEqual(StableHash.hex16("a"), "af63dc4c8601ec8c")
    }),
    ("the id survives a new CoreGraphics display id after re-attach", {
        var moved = Fixture.rawOLED
        moved.cgID = 9
        try expectEqual(DisplayIdentityResolver.resolve([moved])[0].id, Fixture.oled.id)
    }),
    ("identical monitors get distinct ids", {
        var twin = Fixture.rawLCD
        twin.cgID = 8
        let resolved = DisplayIdentityResolver.resolve([Fixture.rawLCD, twin])
        try expect(resolved[0].id != resolved[1].id, "twins share an id")
        try expectEqual(resolved.map(\.fingerprint.ordinal), [0, 1])
        // Without a port to tell them apart they are covered, but their hardware is left alone.
        try expectEqual(resolved.map(\.isAmbiguous), [true, true])
    }),
    ("classification covers built-in, OLED, LCD, unknown and owner overrides", {
        try expectEqual(Fixture.four.map(\.kind), [.builtIn, .oled, .lcd, .unknown])
        let overridden = DisplayIdentityResolver.resolve([Fixture.rawLCD], overrides: [Fixture.lcd.id: .oled])
        try expectEqual(overridden[0].kind, .oled)
        try expectEqual(DisplayClassifier.classify(name: "Sidecar Display", isBuiltIn: false, vendor: 1), .virtual)
        try expectEqual(DisplayClassifier.classify(name: "Color LCD", isBuiltIn: true, vendor: 1, override: .oled), .builtIn)
    }),
    ("a mirror group is one drawable surface with every sink as a member", {
        var mirror = Fixture.rawLCD
        mirror.mirrorsCGID = Fixture.rawOLED.cgID
        let displays = DisplayIdentityResolver.resolve([Fixture.rawBuiltIn, Fixture.rawOLED, mirror])
        let surfaces = MirrorResolver.surfaces(displays)
        try expectEqual(surfaces.count, 2)
        try expectEqual(surfaces.first { $0.primaryCGID == 4 }?.memberCGIDs, [4, 5])
        try expectEqual(surfaces.first { $0.primaryCGID == 1 }?.groupID, nil)
        let groups = MirrorResolver.groupByDisplayID(displays)
        try expectEqual(groups[displays[1].id], displays[1].id)
        try expectEqual(groups[displays[2].id], displays[1].id)
        try expectEqual(groups[displays[0].id], nil)
    }),
]

let strategyTests: [TestCase] = [
    ("auto: built-in dims to zero, displays without a known port get the cover, optics stay honest", {
        let plans = try StrategyResolver.resolve(ArmRequest(), displays: Fixture.four, capabilities: Fixture.fullCapabilities)
        try expectEqual(plans.map(\.mode), [.brightness, .overlay, .overlay, .overlay])
        try expectEqual(plans.map(\.optics), [.black, .black, .contentOnly, .unknown])
        try expect(plans.allSatisfy(\.cover), "every targeted display needs the cover")
        try expectEqual(plans.map(\.zeroBrightness), [true, false, false, false])
    }),
    ("auto never sends standby, and zeroes the table only of an OLED it can attribute", {
        let plans = try StrategyResolver.resolve(ArmRequest(), displays: Fixture.four, capabilities: Fixture.fullCapabilities)
        try expect(plans.allSatisfy { !$0.ddcStandby && !$0.zeroGamma }, "auto opted into a hardware backend")

        let caps = DisplayCapabilities(gamma: true, ddc: true)
        var routed = Fixture.oled
        routed.route = "dispext0"
        let plan = StrategyResolver.automatic(for: routed, caps: caps)
        try expectEqual(plan.mode, .gamma)
        try expectEqual(plan.optics, .black)
        try expect(plan.cover && plan.zeroGamma && !plan.ddcStandby)
        var desk = Fixture.four
        desk[1] = routed
        try expectEqual(try StrategyResolver.resolve(ArmRequest(), displays: desk, capabilities: Fixture.fullCapabilities).map(\.mode),
                        [.brightness, .gamma, .overlay, .overlay])
        try expectEqual(StrategyResolver.automatic(for: routed, caps: DisplayCapabilities()).mode, .overlay)
        // Its port was not known at first. Once it is, the cover alone is not kept.
        let covered = StrategyResolver.automatic(for: Fixture.oled, caps: caps)
        try expectEqual(StrategyResolver.reconcile(ArmRequest(), displays: [routed], capabilities: [routed.id: caps], previous: [covered]), [plan])
        try expectEqual(StrategyResolver.reconcile(ArmRequest(), displays: [routed], capabilities: [:], previous: [covered]), [covered])
        try expectEqual(StrategyResolver.reconcile(ArmRequest(mode: .overlay), displays: [routed], capabilities: [routed.id: caps], previous: [covered]), [covered])
        var twin = routed
        twin.isAmbiguous = true
        try expect(!StrategyResolver.automatic(for: twin, caps: caps).touchesHardware, "a twin was written to")
        var lcd = Fixture.lcd
        lcd.route = "dispext1"
        try expectEqual(StrategyResolver.automatic(for: lcd, caps: caps).mode, .overlay)
    }),
    ("built-in without brightness control falls back to the cover and reports content-only", {
        let plan = StrategyResolver.automatic(for: Fixture.builtIn, caps: DisplayCapabilities())
        try expectEqual(plan.mode, .overlay)
        try expectEqual(plan.optics, .contentOnly)
    }),
    ("--mode-for is strict, --mode falls back per display", {
        try expectThrows(StrategyError.unsupported(displayID: Fixture.builtIn.id, mode: .ddcStandby)) {
            _ = try StrategyResolver.resolve(
                ArmRequest(modeFor: [Fixture.builtIn.id: .ddcStandby]),
                displays: Fixture.four, capabilities: Fixture.fullCapabilities
            )
        }
        let plans = try StrategyResolver.resolve(
            ArmRequest(mode: .ddcStandby), displays: Fixture.four, capabilities: Fixture.fullCapabilities
        )
        try expectEqual(plans.map(\.mode), [.brightness, .ddcStandby, .ddcStandby, .overlay])
        try expectEqual(plans[0].fallbackReason, "mode_unsupported")
        try expectEqual(plans[1].optics, .standby)
    }),
    ("scope selects targets and leaves the rest untouched", {
        let plans = try StrategyResolver.resolve(
            ArmRequest(scope: .external), displays: Fixture.four, capabilities: Fixture.fullCapabilities
        )
        try expectEqual(plans.map(\.target), [false, true, true, true])
        try expectEqual(plans[0].optics, .lit)
        try expect(!plans[0].cover, "an untargeted display must not be covered")
    }),
    ("a selection may not split a mirror group", {
        var mirror = Fixture.rawLCD
        mirror.mirrorsCGID = Fixture.rawOLED.cgID
        let displays = DisplayIdentityResolver.resolve([Fixture.rawBuiltIn, Fixture.rawOLED, mirror])
        try expectThrows(StrategyError.splitMirrorGroup(displays[1].id)) {
            _ = try StrategyResolver.targets(.id(displays[2].id), displays: displays)
        }
        try expectEqual(try StrategyResolver.targets(.external, displays: displays).count, 2)
    }),
    ("an empty inventory and unknown ids are errors, never success", {
        try expectThrows(StrategyError.emptyInventory) {
            _ = try StrategyResolver.resolve(ArmRequest(), displays: [], capabilities: [:])
        }
        try expectThrows(StrategyError.unknownDisplay("d-0000000000000000")) {
            _ = try StrategyResolver.resolve(
                ArmRequest(scope: .id("d-0000000000000000")), displays: Fixture.four, capabilities: [:]
            )
        }
        try expectThrows(StrategyError.noTargets) {
            _ = try StrategyResolver.resolve(
                ArmRequest(scope: .external), displays: [Fixture.builtIn], capabilities: [:]
            )
        }
    }),
]

let inputTests: [TestCase] = [
    ("physical input (pid 0) is swallowed: keys, pointer, scroll and media keys", {
        var policy = InputPolicy()
        for kind in [InputEventKind.keyDown, .keyUp, .pointer, .scroll, .systemDefined, .other] {
            try expectEqual(policy.decide(InputEvent(kind: kind, keyCode: 0, sourcePID: 0)), .swallow)
        }
    }),
    ("synthetic input (pid > 0) passes untouched, including Esc", {
        var policy = InputPolicy()
        try expectEqual(policy.decide(InputEvent(kind: .keyDown, keyCode: 53, sourcePID: 4242)), .pass)
        try expectEqual(policy.decide(InputEvent(kind: .pointer, sourcePID: 77)), .pass)
        try expectEqual(policy.decide(InputEvent(kind: .systemDefined, sourcePID: 1)), .pass)
    }),
    ("a single physical Esc unlocks, its key repeat does not", {
        var policy = InputPolicy()
        try expectEqual(policy.decide(InputEvent(kind: .keyDown, keyCode: 53, sourcePID: 0)), .unlock)
        try expectEqual(policy.decide(InputEvent(kind: .keyDown, keyCode: 53, sourcePID: 0, isRepeat: true)), .swallow)
        try expectEqual(policy.decide(InputEvent(kind: .keyUp, keyCode: 53, sourcePID: 0)), .swallow)
    }),
    ("8 physical Command presses within 4 seconds trigger the emergency reveal", {
        var policy = InputPolicy()
        func press(_ time: TimeInterval, pid: Int64 = 0) -> InputDecision {
            policy.decide(InputEvent(kind: .flagsChanged, keyCode: 55, sourcePID: pid, modifierDown: true, timestamp: time))
        }
        for index in 0..<7 { try expectEqual(press(Double(index) * 0.3), .swallow) }
        try expectEqual(press(2.4), .emergency)
        // Slow presses never accumulate, and synthetic presses never count.
        var slow = CommandTapCounter()
        for index in 0..<20 { try expect(!slow.register(at: Double(index)), "slow presses reached the threshold") }
        for index in 0..<12 { try expectEqual(press(10 + Double(index) * 0.1, pid: 9), .pass) }
    }),
    ("a physical modifier press is swallowed, its release passes so no modifier stays stuck", {
        var policy = InputPolicy()
        try expectEqual(policy.decide(InputEvent(kind: .flagsChanged, keyCode: 59, sourcePID: 0, modifierDown: true)), .swallow)
        try expectEqual(policy.decide(InputEvent(kind: .flagsChanged, keyCode: 59, sourcePID: 0, modifierDown: false)), .pass)
        try expectEqual(policy.decide(InputEvent(kind: .flagsChanged, keyCode: 55, sourcePID: 0, modifierDown: false)), .pass)
    }),
    ("during authentication physical input reaches the system prompt", {
        var policy = InputPolicy()
        policy.phase = .authenticating
        try expectEqual(policy.decide(InputEvent(kind: .keyDown, keyCode: 0, sourcePID: 0)), .pass)
        try expectEqual(policy.decide(InputEvent(kind: .keyDown, keyCode: 53, sourcePID: 0)), .pass)
    }),
    ("the cursor is hidden once per session and shown once, however often it is asked", {
        var lease = CursorLeaseCounter()
        try expect(lease.acquire(), "first acquire must hide")
        lease.confirmHide(true)
        try expect(!lease.acquire(), "a second display must not hide again")
        try expect(!lease.acquire())
        try expect(lease.release(), "release must show")
        try expect(!lease.release(), "a second release must not show again")
        try expectEqual(lease.hideCalls, 1)
        try expectEqual(lease.showCalls, 1)
    }),
]

let ddcTests: [TestCase] = [
    ("VCP 0xD6 = 5 (hard off) is rejected at every layer", {
        try expectThrows(DDCPolicyError.hardOffForbidden) { try DDCPolicy.validateWrite(code: 0xD6, value: 5) }
        try expectThrows(DDCPolicyError.hardOffForbidden) { _ = try DDCFraming.writeRequest(code: 0xD6, value: 5) }
    }),
    ("only luminance and power mode may be written, within range", {
        try DDCPolicy.validateWrite(code: 0xD6, value: 4)
        try DDCPolicy.validateWrite(code: 0xD6, value: 1)
        try DDCPolicy.validateWrite(code: 0x10, value: 100)
        try expectThrows(DDCPolicyError.unsupportedCode(0x60)) { try DDCPolicy.validateWrite(code: 0x60, value: 1) }
        try expectThrows(DDCPolicyError.valueOutOfRange(code: 0x10, value: 101)) {
            try DDCPolicy.validateWrite(code: 0x10, value: 101)
        }
        try expectThrows(DDCPolicyError.valueOutOfRange(code: 0xD6, value: 0)) {
            try DDCPolicy.validateWrite(code: 0xD6, value: 0)
        }
    }),
    ("DDC framing matches the replies recorded on a real monitor", {
        try expectEqual(DDCFraming.readRequest(code: 0x10), [0x82, 0x01, 0x10, 0xAC])
        try expectEqual(try DDCFraming.writeRequest(code: 0xD6, value: 4), [0x84, 0x03, 0xD6, 0x00, 0x04, 0x6A])
        let luminance: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x05, 0xC5, 0x00]
        try expectEqual(DDCFraming.parseReadReply(luminance, code: 0x10), .value(current: 5, maximum: 100))
        let power: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0xD6, 0x00, 0x00, 0x05, 0x00, 0x01, 0x66, 0x00]
        try expectEqual(DDCFraming.parseReadReply(power, code: 0xD6), .value(current: 1, maximum: 5))
        var corrupted = luminance
        corrupted[9] = 0x06
        try expectEqual(DDCFraming.parseReadReply(corrupted, code: 0x10), nil)
        try expectEqual(DDCFraming.parseReadReply(luminance, code: 0xD6), nil)
    }),
    ("standby reads back as 4 or 2, and nothing is verified during the 12 s post-wake cooldown", {
        try expect(DDCPolicy.isStandbyReadback(4) && DDCPolicy.isStandbyReadback(2) && !DDCPolicy.isStandbyReadback(1))
        try expect(!DDCPolicy.canVerify(now: 105, lastWake: 100))
        try expect(DDCPolicy.canVerify(now: 112, lastWake: 100))
        try expect(DDCPolicy.canVerify(now: 5, lastWake: nil))
    }),
    ("topology drift is detected when a display moves, drops or re-mirrors", {
        let baseline = TopologySignature(Fixture.four)
        try expect(!TopologySignature(Fixture.four.reversed()).drifted(from: baseline), "order must not matter")
        var moved = Fixture.four
        moved[1].bounds.x += 10
        try expect(TopologySignature(moved).drifted(from: baseline))
        try expect(TopologySignature(Array(Fixture.four.dropLast())).drifted(from: baseline))
        var inactive = Fixture.four
        inactive[1].isActive = false
        try expect(TopologySignature(inactive).drifted(from: baseline))
    }),
]

let journalTests: [TestCase] = [
    ("the journal is written atomically with owner-only permissions", {
        let directory = temporaryDirectory().appendingPathComponent("state")
        let store = JournalStore(file: directory.appendingPathComponent("recovery.json"))
        var journal = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        journal.recordBrightness(0.41, for: Fixture.builtIn)
        journal = try store.save(journal, expecting: nil)
        try expectEqual(OwnerOnlyFile.permissions(of: directory), 0o700)
        try expectEqual(OwnerOnlyFile.permissions(of: store.file), 0o600)
        try expectEqual(try store.load(), journal)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        try expectEqual(leftovers, ["recovery.json", "recovery.lock"])
        try expectEqual(OwnerOnlyFile.permissions(of: store.lockFile), 0o600)
        try expectEqual(try store.settle(nil, expecting: journal.ownership), .cleared)
        try expectEqual(try store.load(), nil)
    }),
    ("a baseline is recorded once and never overwritten by a later reading", {
        var journal = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        journal.recordBrightness(0.41, for: Fixture.builtIn)
        journal.recordBrightness(0.0, for: Fixture.builtIn)
        journal.recordKeyboard(id: 7, brightness: 0.35)
        journal.recordKeyboard(id: 7, brightness: 0.0)
        let original = GammaTable(red: [0, 1], green: [0, 1], blue: [0, 1])
        journal.recordGamma(original, for: Fixture.oled)
        journal.recordGamma(GammaTable(red: [0, 0], green: [0, 0], blue: [0, 0]), for: Fixture.oled)
        try expectEqual(journal.displays.first { $0.fingerprint == Fixture.builtIn.fingerprint }?.brightness, 0.41)
        try expectEqual(journal.keyboard?.brightness, 0.35)
        try expectEqual(journal.displays.first { $0.fingerprint == Fixture.oled.fingerprint }?.gamma, original)
    }),
    ("a write with a stale epoch is rejected", {
        let store = JournalStore(file: temporaryDirectory().appendingPathComponent("recovery.json"))
        var journal = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 5, ownerPID: 100)
        journal.recordBrightness(0.5, for: Fixture.builtIn)
        journal = try store.save(journal, expecting: nil)
        var stale = journal
        stale.epoch = 4
        try expectThrows(JournalError.staleEpoch(onDisk: 5, attempted: 4)) { try store.save(stale, expecting: journal.ownership) }
        journal.epoch = 6
        try store.save(journal, expecting: journal.ownership)
    }),
    ("a new session may not overwrite another session's unpaid restores", {
        let store = JournalStore(file: temporaryDirectory().appendingPathComponent("recovery.json"))
        var first = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        first.recordBrightness(0.5, for: Fixture.builtIn)
        try store.save(first, expecting: nil)
        let second = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 200)
        try expectThrows(JournalError.foreignSession(first.session)) { try store.save(second, expecting: nil) }
    }),
    ("a malformed or out-of-range journal is refused instead of replayed", {
        try expectThrows(JournalError.malformed("json")) { _ = try RecoveryJournal.decode(Data("{".utf8)) }
        var journal = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        journal.recordBrightness(7, for: Fixture.builtIn)
        try expectThrows(JournalError.malformed("display.brightness")) { try journal.validate() }
        var badGamma = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        badGamma.recordGamma(GammaTable(red: [0, 1], green: [0], blue: [0, 1]), for: Fixture.oled)
        try expectThrows(JournalError.malformed("display.gamma")) { try badGamma.validate() }
        var future = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        future.version = 2
        try expectThrows(JournalError.unsupportedVersion(2)) { try future.validate() }
        let store = JournalStore(file: temporaryDirectory().appendingPathComponent("recovery.json"))
        try OwnerOnlyFile.write(Data("not json".utf8), to: store.file)
        // An unreadable journal on disk is never overwritten, not even by a valid one.
        let valid = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        try expectThrows(JournalError.malformed("json")) { try store.save(valid, expecting: nil) }
        try expectThrows(JournalError.malformed("json")) { try store.adopt(valid, replacing: nil) }
        try expectThrows(JournalError.unsupportedVersion(2)) { try store.save(future, expecting: nil) }
    }),
    ("restore runs in reverse order of mutation and each display gets its own gamma table", {
        var journal = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        journal.recordKeyboard(id: 7, brightness: 0.35)
        journal.recordBrightness(0.41, for: Fixture.builtIn)
        let oledTable = GammaTable(red: [0, 1], green: [0, 1], blue: [0, 1])
        let lcdTable = GammaTable(red: [0, 0.9], green: [0, 0.9], blue: [0, 0.8])
        journal.recordGamma(oledTable, for: Fixture.oled)
        journal.recordStandby(for: Fixture.oled)
        journal.recordGamma(lcdTable, for: Fixture.lcd)
        let actions = RecoveryPlanner.actions(for: journal, online: Fixture.four)
        try expectEqual(actions, [
            .gamma(cgID: 5, fingerprint: Fixture.lcd.fingerprint, table: lcdTable),
            .ddcWake(cgID: 4, fingerprint: Fixture.oled.fingerprint, route: nil),
            .gamma(cgID: 4, fingerprint: Fixture.oled.fingerprint, table: oledTable),
            .brightness(cgID: 1, fingerprint: Fixture.builtIn.fingerprint, value: 0.41),
            .keyboard(id: 7, value: 0.35),
        ])
    }),
    ("an unplugged display leaves recovery debt that is paid when it returns", {
        var journal = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        journal.recordBrightness(0.41, for: Fixture.builtIn)
        journal.recordStandby(for: Fixture.oled)
        journal.recordGamma(GammaTable(red: [0, 1], green: [0, 1], blue: [0, 1]), for: Fixture.oled)
        let withoutOLED = [Fixture.builtIn]
        let actions = RecoveryPlanner.actions(for: journal, online: withoutOLED)
        try expectEqual(actions, [.brightness(cgID: 1, fingerprint: Fixture.builtIn.fingerprint, value: 0.41)])
        let settled = RecoveryPlanner.settle(journal, completed: actions, online: withoutOLED)
        try expect(settled.hasObligations, "the standby debt was dropped")
        try expectEqual(settled.displays.count, 1)
        try expectEqual(settled.displays[0].pending, true)
        try expectEqual(settled.displays[0].gamma, nil)

        var reattached = Fixture.oled
        reattached.cgID = 11
        let later = RecoveryPlanner.actions(for: settled, online: [Fixture.builtIn, reattached])
        try expectEqual(later, [.ddcWake(cgID: 11, fingerprint: Fixture.oled.fingerprint, route: nil)])
        let cleared = RecoveryPlanner.settle(settled, completed: later, online: [Fixture.builtIn, reattached])
        try expect(!cleared.hasObligations, "debt remains after the display returned")
    }),
    ("a value changed by someone else is left alone on restore", {
        try expectEqual(RestoreDecision.decide(current: 0, owned: 0, baseline: 0.41), .restore)
        try expectEqual(RestoreDecision.decide(current: 0.41, owned: 0, baseline: 0.41), .alreadyRestored)
        try expectEqual(RestoreDecision.decide(current: 0.8, owned: 0, baseline: 0.41), .conflict)
    }),
    ("config defaults to Control-Option-L and single-Esc unlock, and survives a round trip", {
        let store = ConfigStore(file: temporaryDirectory().appendingPathComponent("config.json"))
        try expectEqual(store.load(), AppConfig())
        try expectEqual(AppConfig().hotkey.display, "⌃⌥L")
        try expectEqual(AppConfig().requireAuth, false)
        var config = AppConfig()
        config.requireAuth = true
        config.hotkey = Hotkey(keyCode: 11, modifiers: [.control, .command], keyLabel: "b")
        try store.save(config)
        try expectEqual(store.load(), config)
        try expectEqual(store.load().hotkey.display, "⌃⌘B")
        try expectEqual(OwnerOnlyFile.permissions(of: store.file), 0o600)
        try expect(!Hotkey(keyCode: 0, modifiers: [.shift], keyLabel: "A").isUsable)
    }),
]

let sessionTests: [TestCase] = [
    ("arm, Esc and restore walk idle → arming → active → restoring → idle", {
        var model = SessionModel()
        let targets: Set<String> = ["a", "b"]
        try expectEqual(model.handle(.arm(session: "s", requireAuth: false, targets: targets)), [.beginArm(targets: targets)])
        try expectEqual(model.state, .arming)
        try expectEqual(model.handle(.armFinished(epoch: model.epoch, inputShielded: true)), [])
        try expectEqual(model.state, .active)
        try expectEqual(model.handle(.reveal(.owner)), [.beginRestore])
        try expectEqual(model.state, .restoring)
        try expectEqual(model.handle(.restoreFinished(debtRemains: false)), [])
        try expectEqual(model.state, .idle)
        try expectEqual(model.session, nil)
    }),
    ("a repeated on keeps the running session and takes no new baselines", {
        var model = SessionModel()
        _ = model.handle(.arm(session: "first", requireAuth: false, targets: ["a"]))
        try expectEqual(model.handle(.arm(session: "second", requireAuth: false, targets: ["a"])), [.rejectedBusy])
        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
        let epoch = model.epoch
        try expectEqual(model.handle(.arm(session: "second", requireAuth: true, targets: ["a"])), [])
        try expectEqual(model.session, "first")
        try expectEqual(model.epoch, epoch)
        try expectEqual(model.requireAuth, false)
        // The reducer keeps the session; whether the caller hears "done" is decided by `admit`.
        try expectEqual(model.admit(ArmRequest(), running: ArmRequest()), .alreadyRunning)
        try expectEqual(model.admit(ArmRequest(requireAuth: true), running: ArmRequest()), .incompatible("require_auth_differs"))
    }),
    ("a newly attached display is covered at once and bumps the epoch", {
        var model = SessionModel()
        _ = model.handle(.arm(session: "s", requireAuth: false, targets: ["a"]))
        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
        let before = model.epoch
        try expectEqual(model.handle(.topologyChanged(targets: ["a", "b"])), [.cover(["b"])])
        try expectEqual(model.state, .reconciling)
        try expectEqual(model.epoch, before + 1)
        try expectEqual(model.handle(.reconcileFinished(epoch: before, inputShielded: true)), [.ignoredStale])
        try expectEqual(model.state, .reconciling)
        try expectEqual(model.handle(.reconcileFinished(epoch: model.epoch, inputShielded: true)), [])
        try expectEqual(model.state, .active)
        try expectEqual(model.handle(.topologyChanged(targets: ["a", "b"])), [])
    }),
    ("an unplugged display drops its cover and leaves recovery debt", {
        var model = SessionModel()
        _ = model.handle(.arm(session: "s", requireAuth: false, targets: ["a", "b"]))
        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
        try expectEqual(model.handle(.topologyChanged(targets: ["a"])), [.uncover(["b"]), .recordDebt(["b"])])
        _ = model.handle(.reconcileFinished(epoch: model.epoch, inputShielded: true))
        _ = model.handle(.reveal(.owner))
        _ = model.handle(.restoreFinished(debtRemains: true))
        try expectEqual(model.state, .pending)
        try expectEqual(model.handle(.arm(session: "t", requireAuth: false, targets: ["a"])), [.beginArm(targets: ["a"])])
    }),
    ("require-auth gates Esc, a failed attempt returns to blackout, emergency bypasses it", {
        var model = SessionModel()
        _ = model.handle(.arm(session: "s", requireAuth: true, targets: ["a"]))
        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: true))
        try expectEqual(model.handle(.reveal(.owner)), [.beginAuth])
        try expectEqual(model.state, .auth)
        try expectEqual(model.handle(.authFailed), [.resumeShield])
        try expectEqual(model.state, .active)
        try expectEqual(model.handle(.reveal(.owner)), [.beginAuth])
        try expectEqual(model.handle(.authSucceeded), [.beginRestore])
        try expectEqual(model.state, .restoring)

        var locked = SessionModel()
        _ = locked.handle(.arm(session: "s", requireAuth: true, targets: ["a"]))
        _ = locked.handle(.armFinished(epoch: locked.epoch, inputShielded: true))
        try expectEqual(locked.handle(.reveal(.emergency)), [.beginRestore])
    }),
    ("without an input shield the session is degraded, and stale completions are ignored", {
        var model = SessionModel()
        _ = model.handle(.arm(session: "s", requireAuth: false, targets: ["a"]))
        try expectEqual(model.handle(.armFinished(epoch: model.epoch - 1, inputShielded: true)), [.ignoredStale])
        try expectEqual(model.state, .arming)
        _ = model.handle(.armFinished(epoch: model.epoch, inputShielded: false))
        try expectEqual(model.state, .degraded)
        _ = model.handle(.inputShieldChanged(shielded: true))
        try expectEqual(model.state, .active)
        try expectEqual(model.handle(.authSucceeded), [.ignoredStale])
    }),
]
