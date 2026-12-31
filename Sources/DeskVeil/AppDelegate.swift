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
    private var hotkeyStanding = HotkeyStanding()

    private var engine: BlackoutEngine?
    private var server: IPCServer?
    private let updater = Updater()
    private let idleMonitor = IdleVeilMonitor()
    private let statusIndicator = VeilStatusIndicator()
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var floatingPanel: NSPanel?
    private let model = PanelModel()
    private var previewWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []
    private var reopenObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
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
            updateIcon(phase: .idle)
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
        idleMonitor.isPanelVisible = { [weak self] in
            guard let self else { return false }
            return self.popover.isShown || (self.floatingPanel?.isVisible ?? false)
        }
        idleMonitor.useChineseHUD = { UIStrings.isChinese }
        idleMonitor.onTrigger = { [weak self] in _ = self?.engine?.arm() }
        idleMonitor.onStateChange = { [weak self] in self?.refresh() }
        idleMonitor.start(config: config.idleVeil)

        statusIndicator.onOpenSettings = { [weak self] screen in self?.presentSettings(on: screen) }
        statusIndicator.positions = config.badgePositions
        statusIndicator.onMove = { [weak self] positions in
            guard let self else { return }
            self.config.badgePositions = positions
            self.saveConfig()
        }

        wireModel()
        registerHotkey()
        startServer()
        installSignalHandlers()
        installAppObservers()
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
            if !self.popover.isShown, !(self.floatingPanel?.isVisible ?? false) { self.presentPanelFromAppLaunch() }
            self.config.hasShownOnboarding = true
            // Best effort: if it cannot be saved, the panel opens once more after the next launch.
            try? self.configStore.save(self.config)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let reopenObserver {
            DistributedNotificationCenter.default().removeObserver(reopenObserver)
            self.reopenObserver = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        statusIndicator.hideAll()
        floatingPanel?.close()
        idleMonitor.stop()
        server?.stop()
        engine?.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard PanelPresentationPolicy.shouldOpenOnReopen(isPreview: isPreview) else { return false }
        presentPanelFromAppLaunch()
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
        if isPreview {
            PreviewSessionGuard.markClosedByUserIfLeased()
            return
        }
        if (notification.object as? NSWindow) === floatingPanel {
            stopAccessibilityTimer()
            actionNotice = nil
            model.showingSettings = false
            floatingPanel = nil
        }
    }

    // MARK: Wiring

    private func wireModel() {
        model.toggleVeil = { [weak self] in
            guard let self else { return }
            self.closePanels()
            if let result = self.engine?.toggle(), result.exit != .ok, result.exit != .degraded, let message = result.message {
                self.actionNotice = message
                self.refresh()
                self.presentPanelFromAppLaunch()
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
        model.setRestExternalDisplays = { [weak self] enabled in
            guard let self else { return }
            self.config.restExternalDisplays = enabled
            self.saveConfig()
        }
        model.setDisplayKind = { [weak self] id, kind in
            guard let self else { return }
            self.config.kinds[id] = kind
            self.saveConfig()
        }
        model.setMediaPauseLimit = { [weak self] limit in
            guard let self else { return }
            self.config.idleVeil.mediaPauseLimit = limit
            self.idleMonitor.update(config: self.config.idleVeil)
            self.saveConfig()
        }
        model.setShowVeilIndicator = { [weak self] enabled in
            guard let self else { return }
            self.config.showVeilIndicator = enabled
            if enabled { self.statusIndicator.undoDismissal() }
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
            // A recorder left open when a veil starts can still deliver keys. The old shortcut stays then.
            guard let self, self.engine?.permitsShortcutCheck ?? false else { return }
            self.config.hotkey = hotkey
            self.saveConfig()
            self.registerHotkey()
            self.refresh()
        }
        model.settingsShown = { [weak self] in
            self?.recheckHotkey()
            self?.refresh()
        }
        model.openAccessibilitySettings = { [weak self] in
            self?.closePanels()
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
            self?.closePanels()
            self?.updater.checkForUpdates()
        }
        model.installUpdateNow = { [weak self] in
            self?.closePanels()
            self?.updater.installReadyUpdateNow()
        }
        model.setAutomaticUpdates = { [weak self] enabled in
            self?.updater.setAutomaticUpdates(enabled)
        }
        model.openReleases = { [weak self] in
            self?.closePanels()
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
        startPanelMonitoring()
    }

    func popoverDidClose(_ notification: Notification) {
        // The popover can report its close after the floating panel has taken over the same model.
        guard !(floatingPanel?.isVisible ?? false) else { return }
        stopAccessibilityTimer()
        actionNotice = nil
        model.showingSettings = false
    }

    private func startPanelMonitoring() {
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
        hotkeyStanding = engine.hotkeys.registerChecked(
            id: Self.toggleHotkeyID,
            keyCode: UInt32(config.hotkey.keyCode),
            modifiers: HotkeyMonitor.carbonModifiers(config.hotkey.modifiers)
        ) { [weak self] in
            guard let self else { return }
            // The press arrived, so whoever held the shortcut has let go (F-30).
            self.hotkeyStanding.fault = nil
            self.engine?.toggleHotkeyFault = nil
            self.engine?.toggle()
        }
        // The engine reports it, so the panel and `desk-veil status` name the shortcut only while it works.
        engine.toggleHotkeyFault = hotkeyStanding.fault
    }

    /// Other apps take and release shortcuts without telling anyone, so this runs when the owner looks at the
    /// panel, never on a timer. While veiled the last finding stands: the shortcut is a way out.
    private func recheckHotkey() {
        guard engine?.permitsShortcutCheck ?? false else { return }
        registerHotkey()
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

    private func installAppObservers() {
        reopenObserver = DistributedNotificationCenter.default().addObserver(
            forName: AppIdentity.reopenNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, PanelPresentationPolicy.shouldOpenOnReopen(isPreview: self.isPreview) else { return }
                self.presentPanelFromAppLaunch()
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: Menu bar

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = AppIdentity.statusItemAutosaveName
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

    private func closePanels() {
        if popover.isShown { popover.performClose(nil) }
        if let floatingPanel, floatingPanel.isVisible { floatingPanel.close() }
    }

    private func presentPanelFromAppLaunch() {
        if let floatingPanel, floatingPanel.isVisible {
            if engine != nil {
                readIntegrationState()
                recheckHotkey()
                refresh()
            }
            NSApp.activate()
            floatingPanel.makeKeyAndOrderFront(nil)
            return
        }
        let targetScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let buttonWindow = statusItem?.button?.window
        let mode = PanelPresentationPolicy.modeForAppLaunch(
            isVeiled: engine?.isArmed ?? false,
            statusButtonFrame: buttonWindow.map { ScreenRect(x: $0.frame.origin.x, y: $0.frame.origin.y, width: $0.frame.width, height: $0.frame.height) },
            statusWindowVisible: buttonWindow?.isVisible ?? false,
            statusWindowOccludedVisible: buttonWindow?.occlusionState.contains(.visible) ?? false,
            statusWindowAlpha: Double(buttonWindow?.alphaValue ?? 0),
            targetScreenFrame: targetScreen.map { ScreenRect(x: $0.frame.origin.x, y: $0.frame.origin.y, width: $0.frame.width, height: $0.frame.height) }
        )
        switch mode {
        case .popover:
            if !popover.isShown { togglePopover() }
        case .floatingWindow:
            presentFloatingPanel(on: targetScreen)
        }
    }

    /// The status badge was clicked. It is only visible remotely, where the menu bar popover is unreliable.
    private func presentSettings(on screen: NSScreen?) {
        if popover.isShown { popover.performClose(nil) }
        model.showingSettings = true
        presentFloatingPanel(on: screen)
    }

    private func presentFloatingPanel(on screen: NSScreen?) {
        if popover.isShown { popover.performClose(nil) }
        if engine != nil {
            readIntegrationState()
            recheckHotkey()
            refresh()
        }
        let panel: NSPanel
        if let existing = floatingPanel {
            panel = existing
        } else {
            let hosting = NSHostingController(rootView: PanelView(model: model))
            hosting.sizingOptions = .preferredContentSize
            let created = NSPanel(
                contentRect: CGRect(origin: .zero, size: CGSize(width: PanelView.width, height: 360)),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            created.title = "DeskVeil"
            created.isFloatingPanel = true
            created.hidesOnDeactivate = false
            // Strictly below CoverCoordinator's CGShieldingWindowLevel so physical screens stay 100% black
            // while remote desktop viewers can inspect and control DeskVeil cleanly.
            created.level = .floating
            created.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.contentViewController = hosting
            floatingPanel = created
            panel = created
        }
        panel.layoutIfNeeded()
        if let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            let size = panel.frame.size
            let x = visible.midX - size.width / 2
            let y = max(visible.minY + 24, visible.maxY - size.height - 64)
            panel.setFrameOrigin(CGPoint(x: x, y: y))
        }
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        startPanelMonitoring()
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if let floatingPanel, floatingPanel.isVisible {
            floatingPanel.close()
        }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if engine != nil {
                readIntegrationState()
                recheckHotkey()
                refresh()
            }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func refresh(notice: String? = nil) {
        guard let engine else { return }
        let response = engine.status()
        var state = PanelState(response: response, config: config)
        state.hotkeyIsMacOSShortcut = hotkeyStanding.isMacOSShortcut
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
        updateIcon(phase: state.phase)
        statusIndicator.sync(
            enabled: config.showVeilIndicator && !isPreview && response.state != .auth,
            phase: state.phase,
            coveredDisplayIDs: engine.coveredDisplayIDs
        )
    }

    private func updateIcon(phase: PanelState.Phase) {
        guard let button = statusItem?.button else { return }
        button.toolTip = UIStrings.statusItemTooltip(phase: phase)
        if phase == .idle {
            let image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: "DeskVeil")
            image?.isTemplate = true
            button.image = image
            return
        }
        let color: NSColor = switch phase {
        case .active: .systemGreen
        case .degraded: .systemOrange
        case .reconciling: .systemBlue
        case .idle: .labelColor
        }
        let symbolConfig = NSImage.SymbolConfiguration(paletteColors: [color])
        let image = NSImage(systemSymbolName: "eye.slash.fill", accessibilityDescription: "DeskVeil")?
            .withSymbolConfiguration(symbolConfig)
        image?.isTemplate = false
        button.image = image
    }
}
