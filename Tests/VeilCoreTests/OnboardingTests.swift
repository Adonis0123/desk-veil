import Foundation
import VeilCore

let onboardingTests: [TestCase] = [
    ("a config written before onboarding existed decodes with the panel not yet shown", {
        let legacy = Data(#"{"hotkey":{"keyCode":11,"modifiers":9,"keyLabel":"B"},"requireAuth":true,"kinds":{}}"#.utf8)
        let config = try JSONDecoder().decode(AppConfig.self, from: legacy)
        try expectEqual(config.hasShownOnboarding, false)
        try expectEqual(config.requireAuth, true)
        try expectEqual(config.hotkey.display, "⌃⌘B")
        try expectEqual(AppConfig().hasShownOnboarding, false)
    }),
    ("the onboarding flag survives a round trip and leaves the other settings alone", {
        let store = ConfigStore(file: temporaryDirectory().appendingPathComponent("config.json"))
        var config = AppConfig(requireAuth: true)
        config.hasShownOnboarding = true
        try store.save(config)
        try expectEqual(store.load(), config)
        try expectEqual(store.load().hasShownOnboarding, true)
        try expectEqual(store.load().requireAuth, true)
    }),
    ("the panel opens by itself only on a first, foreground, installed, unveiled launch", {
        func present(preview: Bool = false, install: Bool = false, shown: Bool = false, active: Bool = true, veiled: Bool = false) -> Bool {
            Onboarding.shouldPresent(isPreview: preview, needsInstallation: install, hasShown: shown, isActive: active, isVeiled: veiled)
        }
        try expect(present())
        try expect(!present(preview: true), "a preview is only a canvas")
        try expect(!present(install: true), "a copy on a disk image only says where it belongs")
        try expect(!present(shown: true), "shown once, never again")
        try expect(!present(active: false), "a background launch must not take focus")
        try expect(!present(veiled: true), "a veiled session is not interrupted")
    }),
    ("the command is looked for in the system, Homebrew and user directories, in that order", {
        let home = URL(fileURLWithPath: "/home/owner")
        try expectEqual(CommandLineLink.searchLocations(home: home).map(\.path), [
            "/usr/local/bin/desk-veil", "/opt/homebrew/bin/desk-veil", "/home/owner/.local/bin/desk-veil",
        ])
        try expectEqual(CommandLineLink.installLocation(home: home).path, "/home/owner/.local/bin/desk-veil")
        try expectEqual(CommandLineLink.helper(inBundle: URL(fileURLWithPath: "/Applications/DeskVeil.app")).path,
                        "/Applications/DeskVeil.app/Contents/Helpers/desk-veil")
        let locations = CommandLineLink.searchLocations(home: home)
        try expectEqual(CommandLineLink.existingLink(in: locations) { _ in false }, nil)
        try expectEqual(CommandLineLink.existingLink(in: locations) { $0.path.hasPrefix("/opt/") }?.path, "/opt/homebrew/bin/desk-veil")
        try expectEqual(CommandLineLink.installedNotice(locations[2], home: home),
                        "Installed ~/.local/bin/desk-veil. Add ~/.local/bin to PATH if needed.")
        try expectEqual(CommandLineLink.displayPath(locations[0], home: home), "/usr/local/bin/desk-veil")
    }),
    ("linking the command creates the directory, replaces a stale link and never a regular file", {
        let root = temporaryDirectory()
        let home = root.appendingPathComponent("home")
        let helper = CommandLineLink.helper(inBundle: root.appendingPathComponent("DeskVeil.app"))
        try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let location = CommandLineLink.installLocation(home: home)

        try expectEqual(CommandLineLink.existingLink(in: [location]) { FileManager.default.isExecutableFile(atPath: $0.path) }, nil)
        try CommandLineLink.install(helper: helper, at: location)
        try expectEqual(try FileManager.default.destinationOfSymbolicLink(atPath: location.path), helper.path)
        try expect(FileManager.default.isExecutableFile(atPath: location.path))

        // A link left behind by a copy that has since been deleted.
        try FileManager.default.removeItem(at: location)
        try FileManager.default.createSymbolicLink(atPath: location.path, withDestinationPath: root.appendingPathComponent("gone").path)
        try expect(!FileManager.default.isExecutableFile(atPath: location.path), "a dangling link is not an installed command")
        try CommandLineLink.install(helper: helper, at: location)
        try expectEqual(try FileManager.default.destinationOfSymbolicLink(atPath: location.path), helper.path)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: location.deletingLastPathComponent().path)
        try expectEqual(leftovers, ["desk-veil"])

        try FileManager.default.removeItem(at: location)
        try Data("mine".utf8).write(to: location)
        try expectThrows(CommandLineLink.LinkError.occupied) { try CommandLineLink.install(helper: helper, at: location) }
        try expectEqual(try Data(contentsOf: location), Data("mine".utf8))
    }),
    ("update channel allows release feeds only with a valid 32-byte key, signed-feed flags and https GitHub URL", {
        let validKey = Data(repeating: 0x2A, count: 32).base64EncodedString()
        let zeroKey = Data(repeating: 0x00, count: 32).base64EncodedString()
        let validFeed = "https://github.com/Adonis0123/desk-veil/releases/latest/download/appcast.xml"

        try expectEqual(UpdateChannel.resolve(publicKey: nil, feedURL: nil, requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: false, needsInstallation: false), .local)
        try expectEqual(UpdateChannel.resolve(publicKey: "__DESKVEIL_SPARKLE_PUBLIC_KEY__", feedURL: "__DESKVEIL_FEED_URL__", requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: false, needsInstallation: false), .local)
        try expectEqual(UpdateChannel.resolve(publicKey: validKey, feedURL: validFeed, requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: true, needsInstallation: false), .local)
        try expectEqual(UpdateChannel.resolve(publicKey: validKey, feedURL: validFeed, requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: false, needsInstallation: true), .local)
        try expectEqual(UpdateChannel.resolve(publicKey: validKey, feedURL: validFeed, requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: false, needsInstallation: false), .release)

        // Malformed or downgraded configurations must fail closed to .invalid.
        try expectEqual(UpdateChannel.resolve(publicKey: zeroKey, feedURL: validFeed, requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: false, needsInstallation: false), .invalid)
        try expectEqual(UpdateChannel.resolve(publicKey: "not-base64", feedURL: validFeed, requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: false, needsInstallation: false), .invalid)
        try expectEqual(UpdateChannel.resolve(publicKey: validKey, feedURL: "http://github.com/Adonis0123/desk-veil/releases/latest/download/appcast.xml", requireSignedFeed: true, verifyBeforeExtraction: true, isPreview: false, needsInstallation: false), .invalid)
        try expectEqual(UpdateChannel.resolve(publicKey: validKey, feedURL: validFeed, requireSignedFeed: false, verifyBeforeExtraction: true, isPreview: false, needsInstallation: false), .invalid)
        try expectEqual(UpdateChannel.resolve(publicKey: validKey, feedURL: validFeed, requireSignedFeed: true, verifyBeforeExtraction: false, isPreview: false, needsInstallation: false), .invalid)

        try expect(UpdateDeferralRule.shouldDeferUI(isVeiled: true))
        try expect(!UpdateDeferralRule.shouldDeferUI(isVeiled: false))
        try expect(UpdateDeferralRule.canStartManualCheck(channel: .release, isVeiled: false))
        try expect(!UpdateDeferralRule.canStartManualCheck(channel: .release, isVeiled: true))
        try expect(!UpdateDeferralRule.canStartManualCheck(channel: .local, isVeiled: false))
    }),
    ("auto-veil config decodes legacy files as off and enforces countdown, media pause and displaysleep conflict rules", {
        let legacy = Data(#"{"hotkey":{"keyCode":37,"modifiers":3,"keyLabel":"L"},"requireAuth":false,"kinds":{}}"#.utf8)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacy)
        try expectEqual(decoded.idleVeil, IdleVeilConfig(timeout: .off, pauseDuringMedia: true))

        let store = ConfigStore(file: temporaryDirectory().appendingPathComponent("config.json"))
        var updated = AppConfig(idleVeil: IdleVeilConfig(timeout: .fiveMinutes, pauseDuringMedia: false))
        try store.save(updated)
        try expectEqual(store.load().idleVeil, IdleVeilConfig(timeout: .fiveMinutes, pauseDuringMedia: false))

        // Policy states: disabled, waiting, 5s countdown, trigger, and pause guards.
        let fiveMin = IdleVeilConfig(timeout: .fiveMinutes, pauseDuringMedia: true)
        try expectEqual(IdleVeilPolicy.evaluate(config: IdleVeilConfig(timeout: .off), idleSeconds: 999, isVeiled: false, isLocked: false, secureInput: false, mediaHolder: nil), .disabled)
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 100, isVeiled: false, isLocked: false, secureInput: false, mediaHolder: nil), .waiting(remaining: 200))
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 295.2, isVeiled: false, isLocked: false, secureInput: false, mediaHolder: nil), .countdown(secondsLeft: 5))
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 299.1, isVeiled: false, isLocked: false, secureInput: false, mediaHolder: nil), .countdown(secondsLeft: 1))
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 300, isVeiled: false, isLocked: false, secureInput: false, mediaHolder: nil), .trigger)
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 400, isVeiled: true, isLocked: false, secureInput: false, mediaHolder: nil), .paused(reason: "already_veiled"))
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 400, isVeiled: false, isLocked: true, secureInput: false, mediaHolder: nil), .paused(reason: "screen_locked"))
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 400, isVeiled: false, isLocked: false, secureInput: true, mediaHolder: nil), .paused(reason: "secure_input"))
        try expectEqual(IdleVeilPolicy.evaluate(config: fiveMin, idleSeconds: 400, isVeiled: false, isLocked: false, secureInput: false, mediaHolder: "Google Chrome"), .paused(reason: "media_active"))
        updated.idleVeil.pauseDuringMedia = false
        try expectEqual(IdleVeilPolicy.evaluate(config: updated.idleVeil, idleSeconds: 400, isVeiled: false, isLocked: false, secureInput: false, mediaHolder: "Google Chrome"), .trigger)

        // Media holder filter ignores DeskVeil, keep-awake tools and AI drivers, catches real apps.
        let holders = [
            DisplaySleepAssertionHolder(processName: "DeskVeil", pid: 100, assertionType: "PreventUserIdleDisplaySleep", level: 255),
            DisplaySleepAssertionHolder(processName: "caffeinate", pid: 200, assertionType: "PreventUserIdleDisplaySleep", level: 255),
            DisplaySleepAssertionHolder(processName: "Amphetamine", pid: 201, assertionType: "NoDisplaySleepAssertion", level: 255),
            DisplaySleepAssertionHolder(processName: "cua-driver", pid: 202, assertionType: "PreventUserIdleDisplaySleep", level: 255),
            DisplaySleepAssertionHolder(processName: "zoom.us", pid: 300, assertionType: "PreventUserIdleDisplaySleep", level: 255),
        ]
        try expectEqual(IdleVeilPolicy.activeMediaHolder(in: holders, ownPID: 100), "zoom.us")
        try expectEqual(IdleVeilPolicy.activeMediaHolder(in: Array(holders.prefix(4)), ownPID: 100), nil)

        // System displaysleep conflict warning, recommended shorter preset, power-saving cadence & pointer jitter threshold.
        try expectEqual(IdleVeilPolicy.effectiveSleepMinutes(displaySleep: 10, systemSleep: 0), 10)
        try expectEqual(IdleVeilPolicy.effectiveSleepMinutes(displaySleep: 0, systemSleep: 1), 1)
        try expect(IdleVeilPolicy.displaySleepWarning(timeout: .tenMinutes, effectiveSleepMinutes: 10) != nil)
        try expect(IdleVeilPolicy.displaySleepWarning(timeout: .fiveMinutes, effectiveSleepMinutes: 10) == nil)
        try expect(IdleVeilPolicy.displaySleepWarning(timeout: .off, effectiveSleepMinutes: 1) == nil)
        try expectEqual(IdleVeilPolicy.recommendedShorterTimeout(forSleepMinutes: 10), .fiveMinutes)
        try expectEqual(IdleVeilPolicy.recommendedShorterTimeout(forSleepMinutes: 15), .tenMinutes)
        try expectEqual(IdleVeilPolicy.recommendedShorterTimeout(forSleepMinutes: 2), .oneMinute)
        try expectEqual(IdleVeilPolicy.recommendedShorterTimeout(forSleepMinutes: 1), nil)
        try expectEqual(IdleVeilPolicy.recommendedShorterTimeout(forSleepMinutes: 0), nil)
        try expectEqual(IdleVeilPolicy.tapCooldownSeconds(for: .off), 0)
        try expect(IdleVeilPolicy.tapCooldownSeconds(for: .oneMinute) >= 3.0)
        try expectEqual(IdleVeilPolicy.tapCooldownSeconds(for: .fifteenMinutes), 10.0)
        try expectEqual(IdleVeilPolicy.pollIntervalSeconds(remaining: 200), 5.0)
        try expectEqual(IdleVeilPolicy.pollIntervalSeconds(remaining: 15), 1.0)
        try expect(!IdleVeilPolicy.shouldPollMediaAssertions(remaining: 60, panelVisible: false))
        try expect(IdleVeilPolicy.shouldPollMediaAssertions(remaining: 60, panelVisible: true))
        try expect(IdleVeilPolicy.shouldPollMediaAssertions(remaining: 12, panelVisible: false))
        try expect(!IdleVeilPolicy.isSignificantPointerMove(dx: 3, dy: 3))
        try expect(IdleVeilPolicy.isSignificantPointerMove(dx: 3, dy: 4))

        // UI language preference defaults to .system on legacy configs and survives round-trip.
        try expectEqual(decoded.uiLanguage, .system)
        var langConfig = AppConfig(uiLanguage: .zhHans)
        try store.save(langConfig)
        try expectEqual(store.load().uiLanguage, .zhHans)
        langConfig.uiLanguage = .en
        try store.save(langConfig)
        try expectEqual(store.load().uiLanguage, .en)
    }),
    ("external LCD DDC dimming validates baselines, persists recovery debt and defaults enabled on legacy configs", {
        let legacy = Data(#"{"hotkey":{"keyCode":37,"modifiers":3,"keyLabel":"L"},"requireAuth":false,"kinds":{}}"#.utf8)
        try expectEqual(try JSONDecoder().decode(AppConfig.self, from: legacy).dimExternalLCD, true)

        try expectEqual(DDCPolicy.dimmableLuminance(from: .value(current: 65, maximum: 100)), 65)
        try expectEqual(DDCPolicy.dimmableLuminance(from: .value(current: 0, maximum: 100)), nil)
        try expectEqual(DDCPolicy.dimmableLuminance(from: .value(current: 120, maximum: 100)), nil)
        try expectEqual(DDCPolicy.dimmableLuminance(from: .unsupported), nil)
        try expectEqual(DDCPolicy.dimmableLuminance(from: nil), nil)

        var journal = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        journal.recordDDCLuminance(72, for: Fixture.lcd)
        // Write-once: a second read after dimming to 0 must never overwrite the original 72 baseline.
        journal.recordDDCLuminance(0, for: Fixture.lcd)
        try expectEqual(journal.obligation(for: Fixture.lcd)?.ddcLuminance, 72)

        let actions = RecoveryPlanner.actions(for: journal, online: Fixture.four)
        try expectEqual(actions, [
            .ddcLuminance(cgID: Fixture.lcd.cgID, fingerprint: Fixture.lcd.fingerprint, route: Fixture.lcd.route, value: 72),
        ])
        let settled = RecoveryPlanner.settle(journal, completed: actions, online: Fixture.four)
        try expect(!settled.hasObligations)

        // Out-of-range DDC luminance in a corrupt journal is rejected on decode/validate.
        var corrupt = RecoveryJournal(session: RecoveryJournal.newSessionID(), epoch: 1, ownerPID: 100)
        corrupt.recordDDCLuminance(150, for: Fixture.lcd)
        try expectThrows(JournalError.malformed("display.ddcLuminance")) { try corrupt.validate() }
    }),
    ("status badge stays in the menu bar band, clear of the notch", {
        let external = ScreenRect(x: 1512, y: -100, width: 1920, height: 1080)
        let builtIn = ScreenRect(x: 0, y: 0, width: 1512, height: 982)
        func frame(_ width: Double, on screen: ScreenRect, menuBar: Double, notch: Double? = nil) -> ScreenRect {
            StatusBadgePlacement.frame(width: width, expandedWidth: 140, height: 20, screen: screen,
                                       menuBarHeight: menuBar, notchMinX: notch)
        }
        try expectEqual(frame(140, on: external, menuBar: 30), ScreenRect(x: 2188, y: 955, width: 140, height: 20))
        // An auto-hiding menu bar reserves no band.
        try expectEqual(frame(140, on: external, menuBar: 0), ScreenRect(x: 2188, y: 958, width: 140, height: 20))
        try expectEqual(frame(140, on: builtIn, menuBar: 32, notch: 663).maxX, 657)
        let moved = StatusBadgePlacement.frame(width: 20, expandedWidth: 140, height: 20, screen: external,
                                               menuBarHeight: 30, notchMinX: nil, position: 0.5)
        try expectEqual(moved.minX, 2472)
        // Dragged to the far right, the expanded badge still fits.
        try expectEqual(StatusBadgePlacement.frame(width: 20, expandedWidth: 140, height: 20, screen: external,
                                                   menuBarHeight: 30, notchMinX: nil, position: 1).minX, 3292)
        // The dot must not move when the badge expands, or the close button lands under the pointer.
        try expectEqual(frame(20, on: external, menuBar: 30).minX, frame(140, on: external, menuBar: 30).minX)
        try expectEqual(frame(20, on: builtIn, menuBar: 32, notch: 663).minX,
                        frame(140, on: builtIn, menuBar: 32, notch: 663).minX)
    }),
    ("a closed status badge stays closed for the veil and returns for open input or the next veil", {
        var badge = StatusBadgeVisibility()
        badge.update(.veiled)
        badge.dismiss()
        badge.update(.veiled)
        try expect(badge.isDismissed)
        badge.update(.inputOpen)
        try expect(!badge.isDismissed)
        badge.dismiss()
        badge.update(.inputOpen)
        try expect(badge.isDismissed)
        badge.update(.idle)
        badge.update(.veiled)
        try expect(!badge.isDismissed)
    }),
    ("remote status badge defaults on and app reopen falls back to floating window when menu bar item is hidden", {
        let legacy = Data(#"{"hotkey":{"keyCode":37,"modifiers":3,"keyLabel":"L"},"requireAuth":false,"kinds":{}}"#.utf8)
        try expectEqual(try JSONDecoder().decode(AppConfig.self, from: legacy).showVeilIndicator, true)
        try expectEqual(try JSONDecoder().decode(AppConfig.self, from: legacy).badgePositions, [:])

        let store = ConfigStore(file: temporaryDirectory().appendingPathComponent("config.json"))
        let saved = AppConfig(showVeilIndicator: false, badgePositions: ["display": 0.25])
        try store.save(saved)
        try expectEqual(store.load().showVeilIndicator, false)
        try expectEqual(store.load().badgePositions, ["display": 0.25])

        try expect(PanelPresentationPolicy.shouldOpenOnReopen(isPreview: false))
        try expect(!PanelPresentationPolicy.shouldOpenOnReopen(isPreview: true))

        let screen = ScreenRect(x: 0, y: 0, width: 1512, height: 982)
        // Idle + visible status item on right side of top menu bar -> popover.
        try expectEqual(
            PanelPresentationPolicy.modeForAppLaunch(
                isVeiled: false,
                statusButtonFrame: ScreenRect(x: 1180, y: 948, width: 24, height: 24),
                statusWindowVisible: true,
                statusWindowOccludedVisible: true,
                statusWindowAlpha: 1.0,
                targetScreenFrame: screen
            ),
            .popover
        )
        // Veiled + reopen from Spotlight/Applications -> always floating window for reliable remote access.
        try expectEqual(
            PanelPresentationPolicy.modeForAppLaunch(
                isVeiled: true,
                statusButtonFrame: ScreenRect(x: 1180, y: 948, width: 24, height: 24),
                statusWindowVisible: true,
                statusWindowOccludedVisible: true,
                statusWindowAlpha: 1.0,
                targetScreenFrame: screen
            ),
            .floatingWindow
        )
        // Collapsed behind menu bar manager (`<<`) off-screen or left of notch -> floating window.
        try expectEqual(
            PanelPresentationPolicy.modeForAppLaunch(
                isVeiled: false,
                statusButtonFrame: ScreenRect(x: -4200, y: 948, width: 24, height: 24),
                statusWindowVisible: true,
                statusWindowOccludedVisible: true,
                statusWindowAlpha: 1.0,
                targetScreenFrame: screen
            ),
            .floatingWindow
        )
        try expectEqual(
            PanelPresentationPolicy.modeForAppLaunch(
                isVeiled: false,
                statusButtonFrame: ScreenRect(x: 240, y: 948, width: 24, height: 24),
                statusWindowVisible: true,
                statusWindowOccludedVisible: true,
                statusWindowAlpha: 1.0,
                targetScreenFrame: screen
            ),
            .floatingWindow
        )
        // Occluded under notch or faded to alpha 0 -> floating window.
        try expectEqual(
            PanelPresentationPolicy.modeForAppLaunch(
                isVeiled: false,
                statusButtonFrame: ScreenRect(x: 1180, y: 948, width: 24, height: 24),
                statusWindowVisible: true,
                statusWindowOccludedVisible: false,
                statusWindowAlpha: 1.0,
                targetScreenFrame: screen
            ),
            .floatingWindow
        )
        try expectEqual(
            PanelPresentationPolicy.modeForAppLaunch(
                isVeiled: false,
                statusButtonFrame: ScreenRect(x: 1180, y: 948, width: 24, height: 24),
                statusWindowVisible: true,
                statusWindowOccludedVisible: true,
                statusWindowAlpha: 0.0,
                targetScreenFrame: screen
            ),
            .floatingWindow
        )
        // Status item sitting on another display (external display above built-in) -> floating window on target screen.
        try expectEqual(
            PanelPresentationPolicy.modeForAppLaunch(
                isVeiled: false,
                statusButtonFrame: ScreenRect(x: 1180, y: 2020, width: 24, height: 24),
                statusWindowVisible: true,
                statusWindowOccludedVisible: true,
                statusWindowAlpha: 1.0,
                targetScreenFrame: screen
            ),
            .floatingWindow
        )
    }),
]
