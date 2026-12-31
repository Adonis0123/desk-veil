import AppKit
import Foundation
import Sparkle
import VeilCore

/// Manages signed in-app updates through Sparkle 2 without ever interrupting a veiled session.
/// Previews, un-installed copies and local source builds without a release key stay offline (`.local`).
@MainActor
final class Updater: NSObject, @MainActor SPUUpdaterDelegate, @MainActor SPUStandardUserDriverDelegate {
    private static let configuredDefaultsKey = "DeskVeilAutomaticDownloadsConfigured"

    private var engine: SPUUpdater?
    private var observations: [NSKeyValueObservation] = []
    private var immediateInstall: (() -> Void)?

    var onChange: (() -> Void)?
    var isVeiled: () -> Bool = { false }
    var onBeforeRelaunch: (() -> Void)?

    private(set) var channel: UpdateChannel = .local
    private(set) var canCheck = false
    private(set) var automaticUpdates = false
    private(set) var availableVersion: String?
    private(set) var readyToInstallVersion: String?

    var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.6"
    }

    func start(isPreview: Bool, needsInstallation: Bool) {
        guard engine == nil else { return }
        let bundle = Bundle.main
        let info = bundle.infoDictionary ?? [:]
        channel = UpdateChannel.resolve(
            publicKey: info["SUPublicEDKey"] as? String,
            feedURL: info["SUFeedURL"] as? String,
            requireSignedFeed: info["SURequireSignedFeed"] as? Bool == true,
            verifyBeforeExtraction: info["SUVerifyUpdateBeforeExtraction"] as? Bool == true,
            isPreview: isPreview,
            needsInstallation: needsInstallation
        )
        guard channel == .release else {
            onChange?()
            return
        }
        let driver = SPUStandardUserDriver(hostBundle: bundle, delegate: self)
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: self)
        guard updater.feedURL?.absoluteString == info["SUFeedURL"] as? String else {
            channel = .invalid
            onChange?()
            return
        }
        do {
            try updater.start()
        } catch {
            channel = .invalid
            onChange?()
            return
        }
        // Enable silent background downloads once for release builds so updates are ready to install immediately.
        if !UserDefaults.standard.bool(forKey: Self.configuredDefaultsKey) {
            updater.automaticallyChecksForUpdates = true
            if updater.allowsAutomaticUpdates {
                updater.automaticallyDownloadsUpdates = true
            }
            UserDefaults.standard.set(true, forKey: Self.configuredDefaultsKey)
        }
        engine = updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.refresh() }
            },
        ]
        refresh()
    }

    private func refresh() {
        guard let updater = engine else { return }
        canCheck = updater.canCheckForUpdates
        automaticUpdates = updater.automaticallyChecksForUpdates
        onChange?()
    }

    func setAutomaticUpdates(_ enabled: Bool) {
        guard let updater = engine else { return }
        updater.automaticallyChecksForUpdates = enabled
        if updater.allowsAutomaticUpdates {
            updater.automaticallyDownloadsUpdates = enabled
        }
        refresh()
    }

    func checkForUpdates() {
        guard UpdateDeferralRule.canStartManualCheck(channel: channel, isVeiled: isVeiled()),
              let engine, engine.canCheckForUpdates else { return }
        engine.checkForUpdates()
        refresh()
    }

    func installReadyUpdateNow() {
        guard !isVeiled(), let handler = immediateInstall else { return }
        immediateInstall = nil
        readyToInstallVersion = nil
        onChange?()
        handler()
    }

    func openReleasesPage() {
        if let url = URL(string: UpdateChannel.releasesPage) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: SPUStandardUserDriverDelegate

    // Menu bar apps have no Dock icon, so bring scheduled updates into the menu bar gently.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        if UpdateDeferralRule.shouldDeferUI(isVeiled: isVeiled()) {
            availableVersion = String(update.displayVersionString.prefix(36))
            onChange?()
            return false
        }
        return immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !state.userInitiated else { return }
        availableVersion = String(update.displayVersionString.prefix(36))
        onChange?()
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        availableVersion = nil
        onChange?()
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
        onChange?()
    }

    // MARK: SPUUpdaterDelegate

    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        readyToInstallVersion = String(item.displayVersionString.prefix(36))
        immediateInstall = immediateInstallHandler
        onChange?()
        // Return false so Sparkle still installs on quit automatically if the user doesn't click Restart Now.
        return false
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        // Restore every display before Sparkle terminates and swaps the bundle.
        onBeforeRelaunch?()
    }
}
