import AppKit
import SwiftUI
import VeilCore
import VeilHardware
import VeilMac
import VeilProtocol

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    static let toggleHotkeyID: UInt32 = 1

    private let isPreview: Bool
    private let paths = VeilPaths.standard()
    private lazy var configStore = ConfigStore(file: paths.config)
    private var config = AppConfig()
    private var hotkeyRegistered = true

    private var engine: BlackoutEngine?
    private var server: IPCServer?
    private let updater = Updater()
    private let idleMonitor = IdleVeilMonitor()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private let model = PanelModel()
    private var previewWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []
    /// Read at launch, when the panel opens and after a change, not on every engine update.
    private var launchAtLogin = false
    private var commandLineInstalled = true
    /// Stays until the panel closes, so an engine update does not wipe what a click just reported.
    private var actionNotice: String?
    private var accessibilityTimer: Timer?
    private var onboardingChecked = false

    init(isPreview: Bool) {
        self.isPreview = isPreview
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if isPreview {
            previewWindow = PreviewScenes.run(delegate: self)
            return
        }
        if AppInstallGuard.shouldDeferSystemIntegration {
            // WHY: Run from a disk image or a translocated copy, this is not the installed app. The installed
            // one may be veiling right now and owns the journal, the shortcuts and the socket. This copy only
            // says where it should live: it starts no engine, reads no journal, registers no shortcut, opens no
            // socket and asks for no permission.
            model.quit = { NSApp.terminate(nil) }
            model.state = PanelState.installationRequired
            installStatusItem()
            updateIcon(veiled: false)
            return
        }
        // A watchdog that exits early must not kill the app through a broken pipe.
        signal(SIGPIPE, SIG_IGN)
        config = configStore.load()
        UIStrings.preference = config.uiLanguage

        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/desk-veil")
        let engine = BlackoutEngine(paths: paths, helper: FileManager.default.isExecutableFile(atPath: helper.path) ? helper : nil)
        engine.configuration = { [weak self] in self?.config ?? AppConfig() }
        engine.onChange = { [weak self] in self?.refresh() }
        self.engine = engine
        engine.start()

        updater.isVeiled = { [weak self] in self?.engine?.isArmed ?? false }
        updater.onBeforeRelaunch = { [weak self] in self?.engine?.shutdown() }
        updater.onChange = { [weak self] in self?.refresh() }
        updater.start(isPreview: isPreview, needsInstallation: AppInstallGuard.shouldDeferSystemIntegration)

        idleMonitor.isVeiled = { [weak self] in self?.engine?.isArmed ?? false }
        idleMonitor.isPanelVisible = { [weak self] in self?.popover.isShown ?? false }
        idleMonitor.useChineseHUD = { UIStrings.isChinese }
        idleMonitor.onTrigger = { [weak self] in _ = self?.engine?.arm() }
        idleMonitor.onStateChange = { [weak self] in self?.refresh() }
        idleMonitor.start(config: config.idleVeil)

        wireModel()
        registerHotkey()
        startServer()
        installSignalHandlers()
        if PreviewSessionGuard.shouldShowMenuBarIcon(isPreview: isPreview) { installStatusItem() }
        readIntegrationState()
        refresh()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // WHY: An accessory app is not active yet in `applicationDidFinishLaunching`. A launch from Spotlight
        // or Finder activates it right after; `open -g` and a login item never do, and get no panel.
        guard !onboardingChecked, engine != nil else { return }
        let veiled = engine?.isArmed ?? false
        guard Onboarding.shouldPresent(
            isPreview: isPreview, needsInstallation: AppInstallGuard.shouldDeferSystemIntegration,
            hasShown: config.hasShownOnboarding, isActive: NSApp.isActive, isVeiled: veiled
        ) else {
            // A veiled session only postpones it.
            onboardingChecked = !veiled
            return
        }
        onboardingChecked = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.statusItem?.button != nil else { return }
            if !self.popover.isShown { self.togglePopover() }
            self.config.hasShownOnboarding = true
            // Best effort: if it cannot be saved, the panel opens once more after the next launch.
            try? self.configStore.save(self.config)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        idleMonitor.stop()
        server?.stop()
        engine?.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !isPreview, !(engine?.isArmed ?? false), !popover.isShown {
            togglePopover()
        }
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        PreviewSessionGuard.shouldTerminateAfterWindowDismiss(
            isLivePreview: isPreview && PreviewScenes.snapshotOutput == nil,
            isSnapshotRender: isPreview && PreviewScenes.snapshotOutput != nil,
            hasVisiblePreviewWindow: previewWindow?.isVisible ?? false,
            defaultResult: false
        )
    }

    func windowWillClose(_ notification: Notification) {
        guard isPreview else { return }
        PreviewSessionGuard.markClosedByUserIfLeased()
    }

    // MARK: Wiring

    private func wireModel() {
        model.toggleVeil = { [weak self] in
            guard let self else { return }
            self.popover.performClose(nil)
            if let result = self.engine?.toggle(), result.exit != .ok, result.exit != .degraded, let message = result.message {
                self.actionNotice = message
                self.refresh()
                if !self.popover.isShown { self.togglePopover() }
            }
        }
        model.setRequireAuth = { [weak self] enabled in
            guard let self else { return }
            self.config.requireAuth = enabled
            self.saveConfig()
        }
        model.setDimExternalLCD = { [weak self] enabled in
            guard let self else { return }
            self.config.dimExternalLCD = enabled
            self.saveConfig()
        }
        model.setUILanguage = { [weak self] language in
            guard let self else { return }
            self.config.uiLanguage = language
            UIStrings.preference = language
            self.saveConfig()
        }
        model.setIdleVeilTimeout = { [weak self] timeout in
            guard let self else { return }
            self.config.idleVeil.timeout = timeout
            self.idleMonitor.update(config: self.config.idleVeil)
            self.saveConfig()
        }
        model.setIdleVeilPauseDuringMedia = { [weak self] enabled in
            guard let self else { return }
            self.config.idleVeil.pauseDuringMedia = enabled
            self.idleMonitor.update(config: self.config.idleVeil)
            self.saveConfig()
        }
        model.setHotkey = { [weak self] hotkey in
            guard let self else { return }
            self.config.hotkey = hotkey
            self.saveConfig()
            self.registerHotkey()
            self.refresh()
        }
        model.openAccessibilitySettings = { [weak self] in
            self?.popover.performClose(nil)
            // The only place DeskVeil asks for a permission, and only because the owner pressed the button.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        model.setLaunchAtLogin = { [weak self] enabled in
            guard let self else { return }
            let result = LaunchAtLogin.set(enabled)
            self.launchAtLogin = result.isEnabled
            self.actionNotice = result.failed
                ? "Start at Login could not be changed. Check System Settings, General, Login Items."
                : nil
            self.refresh()
        }
        model.installCommandLine = { [weak self] in
            guard let self else { return }
            let home = FileManager.default.homeDirectoryForCurrentUser
            let location = CommandLineLink.preferredInstallLocation(home: home)
            do {
                try CommandLineLink.install(helper: CommandLineLink.helper(inBundle: Bundle.main.bundleURL), at: location)
                self.actionNotice = CommandLineLink.installedNotice(location, home: home)
            } catch CommandLineLink.LinkError.occupied {
                self.actionNotice = "\(CommandLineLink.displayPath(location, home: home)) is a file DeskVeil did not create. Move it away, then try again."
            } catch {
                self.actionNotice = "\(CommandLineLink.displayPath(location, home: home)) could not be created."
            }
            self.readIntegrationState()
            self.refresh()
        }
        model.checkForUpdates = { [weak self] in
            self?.popover.performClose(nil)
            self?.updater.checkForUpdates()
        }
        model.installUpdateNow = { [weak self] in
            self?.popover.performClose(nil)
            self?.updater.installReadyUpdateNow()
        }
        model.setAutomaticUpdates = { [weak self] enabled in
            self?.updater.setAutomaticUpdates(enabled)
        }
        model.openReleases = { [weak self] in
            self?.popover.performClose(nil)
            self?.updater.openReleasesPage()
        }
        model.quit = { NSApp.terminate(nil) }
    }

    /// One login item query and three `stat` calls. Only the installed app gets here (invariants 9 and 17).
    private func readIntegrationState() {
        guard !isPreview, !AppInstallGuard.shouldDeferSystemIntegration else { return }
        launchAtLogin = LaunchAtLogin.isEnabled
        commandLineInstalled = CommandLineLink.existingLink(home: FileManager.default.homeDirectoryForCurrentUser) != nil
    }

    // MARK: Popover

    func popoverDidShow(_ notification: Notification) {
        guard !isPreview, engine != nil else { return }
        idleMonitor.refreshNow()
        guard !PermissionProbe.accessibility else { return }
        // WHY: The owner grants Accessibility in System Settings while this panel may still be open. One
        // preflight read per second, only while the panel is open and the permission is missing; it stops at
        // the grant and when the panel closes, so an idle app polls nothing.
        accessibilityTimer?.invalidate()
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, PermissionProbe.accessibility else { return }
                self.stopAccessibilityTimer()
                self.refresh()
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        stopAccessibilityTimer()
        actionNotice = nil
        model.showingSettings = false
    }

    private func stopAccessibilityTimer() {
        accessibilityTimer?.invalidate()
        accessibilityTimer = nil
    }

    private func saveConfig() {
        do {
            try configStore.save(config)
            refresh()
        } catch {
            refresh(notice: "Settings could not be saved. They apply until DeskVeil quits.")
        }
    }

    private func registerHotkey() {
        guard let engine else { return }
        hotkeyRegistered = engine.hotkeys.register(
            id: Self.toggleHotkeyID,
            keyCode: UInt32(config.hotkey.keyCode),
            modifiers: HotkeyMonitor.carbonModifiers(config.hotkey.modifiers)
        ) { [weak self] in
            self?.engine?.toggle()
        }
        // The engine reports it, so the panel and `desk-veil status` name the shortcut only while it works.
        engine.toggleHotkeyRegistered = hotkeyRegistered
    }

    private func startServer() {
        let server = IPCServer(socket: paths.socket) { [weak self] request, reply in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else {
                        reply(.failure(request.op, .unavailable, "DeskVeil is quitting.", state: .unavailable))
                        return
                    }
                    self.handle(request, reply: reply)
                }
            }
        }
        do {
            try server.start()
            self.server = server
        } catch {
            // The menu and the shortcut still work without the CLI socket. A socket that another DeskVeil
            // answers on is left to it.
            self.server = nil
        }
    }

    private func handle(_ request: IPCRequest, reply: @escaping IPCServer.Reply) {
        guard let engine else {
            reply(.failure(request.op, .unavailable, "DeskVeil is starting.", state: .unavailable))
            return
        }
        switch request.op {
        case .on:
            guard let arm = request.armRequest else {
                reply(.failure(.on, .usage, "Unknown display selection."))
                return
            }
            reply(engine.arm(arm))
        case .off:
            engine.off { reply($0) }
        case .probe:
            guard request.live == true, let arm = request.armRequest else {
                reply(engine.status(.probe))
                return
            }
            engine.liveProbe(arm) { reply($0) }
        case .status, .displays, .doctor:
            reply(engine.status(request.op))
        case .invalid:
            reply(.failure(.invalid, .usage, "Unknown operation."))
        }
    }

    private func installSignalHandlers() {
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        item.button?.setAccessibilityLabel("DeskVeil")
        statusItem = item
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        let hosting = NSHostingController(rootView: PanelView(model: model))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if engine != nil {
                readIntegrationState()
                refresh()
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func refresh(notice: String? = nil) {
        guard let engine else { return }
        var state = PanelState(response: engine.status(), config: config)
        state.hotkeyRegistered = hotkeyRegistered
        state.ownerAuthAvailable = PermissionProbe.ownerAuthentication
        state.accessibilityGranted = PermissionProbe.accessibility
        state.needsInstallation = AppInstallGuard.shouldDeferSystemIntegration
        state.launchAtLoginAvailable = true
        state.launchAtLogin = launchAtLogin
        state.commandLineInstallAvailable = true
        state.commandLineInstalled = commandLineInstalled
        state.appVersion = updater.appVersion
        state.updateChannel = updater.channel
        state.canCheckForUpdates = updater.canCheck
        state.automaticUpdates = updater.automaticUpdates
        state.updateAvailableVersion = updater.availableVersion
        state.updateReadyVersion = updater.readyToInstallVersion
        let conflictMinutes = IdleVeilPolicy.conflictingSleepMinutes(
            timeout: config.idleVeil.timeout,
            effectiveSleepMinutes: config.idleVeil.timeout == .off ? nil : SystemDisplaySleep.effectiveMinutes()
        )
        state.idleVeilConflictMinutes = conflictMinutes
        state.idleVeilRecommendedTimeout = conflictMinutes.flatMap {
            IdleVeilPolicy.recommendedShorterTimeout(forSleepMinutes: $0)
        }
        state.idleVeilMediaHolder = idleMonitor.activeMediaHolder
        if let notice = notice ?? actionNotice { state.notice = notice }
        if model.state != state { model.state = state }
        updateIcon(veiled: state.isVeiled)
    }

    private func updateIcon(veiled: Bool) {
        let image = NSImage(systemSymbolName: veiled ? "eye.slash.fill" : "eye.slash", accessibilityDescription: "DeskVeil")
        image?.isTemplate = true
        statusItem?.button?.image = image
    }
}
