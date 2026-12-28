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
]
