import Foundation
import VeilCore

/// An EDID with one DisplayID extension holding a Display Parameters block whose technology byte is `value`.
private func edid(version: UInt8 = 0x20, technology value: UInt8, blockLength: UInt8 = 29, breakChecksum: Bool = false) -> [UInt8] {
    var base = [UInt8](repeating: 0, count: 128)
    base.replaceSubrange(0..<16, with: [0, 255, 255, 255, 255, 255, 255, 0, 0x31, 0x03, 0x34, 0x12, 1, 2, 0, 0])
    base[126] = 1
    base[127] = 0 &- base.reduce(0, &+)
    var block = [UInt8](repeating: 0, count: 128)
    block[0] = 0x70
    block[1] = version
    block[2] = 4 + 32
    // An unrelated block comes first, so the walk has to use its length.
    block.replaceSubrange(5..<9, with: [0x22, 0, 1, 0xFF])
    block[9] = 0x21
    block[11] = blockLength
    block[12 + 27] = value
    block[127] = 0 &- block.reduce(0, &+) &+ (breakChecksum ? 1 : 0)
    return base + block
}

let panelCareTests: [TestCase] = [
    ("the panel type is read from a DisplayID 2 block and from nothing else", {
        try expectEqual(EDIDSummary(edid(technology: 0x24))?.technology, .oled)
        try expectEqual(EDIDSummary(edid(technology: 0x14))?.technology, .lcd)
        try expectEqual(EDIDSummary(edid(technology: 0xA4))?.technology, .oled) // bit 7 is a theme preference
        try expectEqual(EDIDSummary(edid(technology: 0x04))?.technology, nil) // not specified
        try expectEqual(EDIDSummary(edid(version: 0x12, technology: 0x24))?.technology, nil) // DisplayID 1 has no such field
        try expectEqual(EDIDSummary(edid(technology: 0x24, blockLength: 200))?.technology, nil) // a length past the section
        try expectEqual(EDIDSummary(edid(technology: 0x24, breakChecksum: true))?.technology, nil)
        try expectEqual(EDIDSummary(edid(technology: 0x24))?.identity, .init(vendor: 0x3103, model: 0x1234, serial: 0x0201))
        try expectEqual(EDIDSummary(Array(edid(technology: 0x24).prefix(200)))?.technology, nil) // a cut-off extension
        var damaged = edid(technology: 0x24)
        damaged[20] = 1
        try expect(EDIDSummary(damaged) == nil, "a bad base checksum")
        try expect(EDIDSummary([]) == nil)
        try expect(EDIDSummary([UInt8](repeating: 1, count: 256)) == nil)
    }),
    ("the declared panel type beats the name, and the owner beats both", {
        func kind(_ name: String, _ technology: PanelTechnology?, _ override: DisplayKind? = nil) -> DisplayKind {
            DisplayClassifier.classify(name: name, isBuiltIn: false, vendor: 1, technology: technology, override: override)
        }
        try expectEqual(kind("AW3225QF", .oled), .oled)
        try expectEqual(kind("AW3225QF", nil), .lcd)
        try expectEqual(kind("Fake OLED", .lcd), .lcd)
        try expectEqual(kind("AW3225QF", .lcd, .oled), .oled)
        try expectEqual(kind("Virtual 16:9", .lcd), .virtual)
        var raw = Fixture.rawLCD
        raw.technology = .oled
        try expectEqual(DisplayIdentityResolver.resolve([raw])[0].kind, .oled)
    }),
    ("a video holds auto-veil back only up to the limit", {
        func decide(_ idle: TimeInterval, _ limit: MediaPauseLimit, timeout: IdleVeilTimeout = .fiveMinutes, holder: String? = "Google Chrome") -> IdleVeilDecision {
            IdleVeilPolicy.evaluate(config: IdleVeilConfig(timeout: timeout, mediaPauseLimit: limit), idleSeconds: idle,
                                    isVeiled: false, isLocked: false, secureInput: false, mediaHolder: holder)
        }
        try expectEqual(decide(3590, .oneHour), .paused(reason: "media_active"))
        try expectEqual(decide(3596, .oneHour), .countdown(secondsLeft: 4))
        try expectEqual(decide(3600, .oneHour), .trigger)
        try expectEqual(decide(300, .oneHour, holder: nil), .trigger)
        try expectEqual(decide(86_400, .unlimited), .paused(reason: "media_active"))
        try expectEqual(decide(1790, .thirtyMinutes, timeout: .thirtyMinutes), .paused(reason: "media_active"))
        let legacy = Data(#"{"timeout":300,"pauseDuringMedia":true}"#.utf8)
        try expectEqual(try JSONDecoder().decode(IdleVeilConfig.self, from: legacy).mediaPauseLimit, .oneHour)
    }),
    ("only an automatic plan of an attributable DDC monitor may rest, and it is off by default", {
        try expectEqual(AppConfig().restExternalDisplays, false)
        let plan = StrategyResolver.automatic(for: Fixture.oled, caps: DisplayCapabilities(ddc: true))
        var routed = Fixture.oled
        routed.route = "dispext0"
        func applies(_ display: DisplaySnapshot = routed, _ request: ArmRequest = ArmRequest(), plan: DisplayPlan = plan,
                     ddc: Bool = true, excluded: Set<String> = []) -> Bool {
            ExternalRest.applies(to: display, plan: plan, request: request, ddc: ddc, excluded: excluded)
        }
        try expect(applies())
        try expect(!applies(ddc: false))
        try expect(!applies(excluded: [Fixture.oled.id]), "one failure is enough for a session")
        try expect(!applies(Fixture.oled), "without a port nobody could wake it after a crash")
        try expect(!applies(routed, ArmRequest(mode: .overlay)), "a mode asked for by name stays")
        try expect(applies(routed, ArmRequest(mode: .overlay, modeFor: [Fixture.oled.id: .auto])))
        try expect(!applies(plan: .untargeted(Fixture.oled.id)))
        try expect(!applies(plan: ExternalRest.resting(plan)), "already resting")
        var twin = routed
        twin.isAmbiguous = true
        try expect(!applies(twin), "never write to a monitor that cannot be attributed")
        // An OLED with a zero table rests like one under the cover, and keeps the table when standby is undone.
        let dark = StrategyResolver.automatic(for: routed, caps: DisplayCapabilities(gamma: true, ddc: true))
        try expect(dark.zeroGamma && applies(plan: dark))
        let resting = ExternalRest.resting(dark)
        try expect(resting.zeroGamma && !applies(plan: resting))
        try expectEqual(ExternalRest.abandoned(resting, kind: .oled), dark)
        let after = StrategyResolver.reconcile(ArmRequest(), displays: [routed],
                                               capabilities: [routed.id: DisplayCapabilities(gamma: true, ddc: true)],
                                               previous: [resting], quarantined: [routed.id])
        try expect(after[0].zeroGamma && !after[0].ddcStandby, "a rolled back standby brought the pointer back")
        try expect(!ExternalRest.isDue(veiledFor: 299))
        try expect(ExternalRest.isDue(veiledFor: 300))
    }),
    ("a resting plan satisfies the standby guard and voids a pending dim", {
        let resting = ExternalRest.resting(StrategyResolver.automatic(for: Fixture.lcd, caps: DisplayCapabilities(ddc: true)))
        let context = StandbyContext(session: "s", epoch: 2, supervised: true, displays: [Fixture.lcd], plans: [resting])
        try expect(StandbyGuard(session: "s", epoch: 2, displayID: Fixture.lcd.id, route: Fixture.lcd.route).permits(context))
        try expect(!LuminanceGuard(session: "s", epoch: 2, displayID: Fixture.lcd.id, route: Fixture.lcd.route).permits(context))
        // A quarantined monitor falls back to the cover, also when the automatic mode put it to rest.
        let after = StrategyResolver.reconcile(ArmRequest(), displays: [Fixture.lcd], capabilities: [:], previous: [resting],
                                               quarantined: [Fixture.lcd.id])
        try expectEqual(after[0].mode, .overlay)
        try expectEqual(after[0].ddcStandby, false)
    }),
    ("the backlight is checked once a minute and given up on after three corrections", {
        var hold = LuminanceHold(sentAt: 100)
        try expect(!hold.beginCheck(at: 159))
        try expect(hold.beginCheck(at: 160))
        try expect(!hold.beginCheck(at: 161), "one check per interval")
        hold.record(.unanswered)
        try expect(!hold.isConfirmed)
        hold.record(.held)
        try expect(hold.isConfirmed)
        for _ in 0..<2 {
            hold.beginCorrection()
            hold.record(.corrected)
        }
        hold.beginCorrection()
        hold.refundCorrection()
        try expect(hold.isConfirmed)
        try expect(hold.beginCheck(at: 1000), "a cancelled write is refunded")
        hold.beginCorrection()
        hold.record(.corrected)
        try expect(!hold.isConfirmed)
        hold.resumed(at: 2000)
        try expect(!hold.isConfirmed, "a cancelled prompt does not refill the budget")
        var failing = LuminanceHold(sentAt: 0)
        for _ in 0..<3 {
            failing.beginCorrection()
            failing.record(.correctionFailed)
        }
        try expect(!failing.beginCheck(at: 1000), "failed writes use the budget too")
        try expect(!hold.beginCheck(at: 5000), "a monitor that never reports 0 is not written to for ever")
    }),
]
