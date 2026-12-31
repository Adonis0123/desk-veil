import AppKit
import SwiftUI
import VeilCore
import VeilMac
import VeilProtocol

/// Renders the menu bar panel from fixed data, for `macos-dev.py preview`.
///
/// A preview process is only a canvas. It adds no status item, registers no shortcut, opens no socket, starts
/// no event tap and never touches display hardware or privacy permissions.
@MainActor
enum PreviewScenes {
    static let all = ["idle", "active", "settings", "conflict", "settingsConflict", "settingsBuiltInOnly", "settingsShortcutHeld", "settingsShortcutMacOS", "resting", "indicator", "indicatorCompact", "degraded", "empty", "builtInOnly", "reconciling"]

    private static func report(
        _ id: String, _ name: String, _ kind: DisplayKind, target: Bool, phase: DisplayPhase,
        mode: AppliedMode, optics: Optics
    ) -> DisplayReport {
        DisplayReport(id: id, name: name, kind: kind, target: target, online: true, group: nil, phase: phase,
                      mode: mode, optics: optics, capture: target ? .pass : .unknown, restore: target ? .armed : .clean)
    }

    private static let builtInID = "d-0000000000000001"
    private static let oledID = "d-0000000000000002"
    private static let lcdID = "d-0000000000000003"

    static func state(for scene: String) -> PanelState {
        let config = AppConfig()
        let veiled = [
            report(builtInID, "Built-in Display", .builtIn, target: true, phase: .verified, mode: .brightness, optics: .black),
            report(oledID, "Studio OLED 27", .oled, target: true, phase: .verified, mode: .overlay, optics: .black),
            report(lcdID, "Office LCD 24", .lcd, target: true, phase: .verified, mode: .overlay, optics: .contentOnly),
        ]
        let idle = [
            report(builtInID, "Built-in Display", .builtIn, target: false, phase: .idle, mode: .brightness, optics: .lit),
            report(oledID, "Studio OLED 27", .oled, target: false, phase: .idle, mode: .overlay, optics: .lit),
            report(lcdID, "Office LCD 27", .lcd, target: false, phase: .idle, mode: .overlay, optics: .lit),
        ]
        var state: PanelState
        switch scene {
        case "active":
            // Started with `desk-veil on --require-auth` while the saved preference is off: the subtitle must
            // follow the session.
            let checks = [
                Check(key: "unlock", result: .pass, reason: "esc_then_owner_auth"),
                Check(key: "emergency", result: .pass, reason: "eight_command_presses"),
                Check(id: lcdID, key: "backend.ddc-dim", result: .pass, reason: "luminance_dimmed"),
            ]
            state = PanelState(response: VeilResponse(op: .status, state: .active, scope: "all", coverage: .all,
                                                      awake: true, input: .active, ready: true, displays: veiled, checks: checks),
                               config: config)
        case "settings", "settingsShortcutHeld", "settingsShortcutMacOS":
            var checks = [
                Check(id: lcdID, key: "backend.ddc-dim", result: .pass, reason: "will_dim_luminance"),
            ]
            if scene == "settingsShortcutHeld" {
                checks.append(Check(key: "toggle.key", result: .fail, reason: HotkeyStanding.Fault.heldByAnotherApp.rawValue))
            }
            state = PanelState(response: VeilResponse(op: .status, displays: idle, checks: checks), config: config)
            state.accessibilityGranted = true
            state.commandLineInstalled = false
            state.idleVeilTimeout = .fiveMinutes
            state.hotkeyIsMacOSShortcut = scene == "settingsShortcutMacOS"
        case "resting":
            // The OLED already rests; the LCD waits for its turn.
            var resting = veiled
            resting[1].mode = .ddcStandby
            resting[1].optics = .standby
            let checks = [
                Check(key: "unlock", result: .pass, reason: "single_esc"),
                Check(id: lcdID, key: "backend.ddc-rest", result: .pass, reason: "rest_scheduled"),
            ]
            state = PanelState(response: VeilResponse(op: .status, state: .active, scope: "all", coverage: .all,
                                                      awake: true, input: .active, ready: true, displays: resting, checks: checks),
                               config: AppConfig(restExternalDisplays: true))
        case "conflict", "settingsConflict":
            let checks = [
                Check(id: lcdID, key: "backend.ddc-dim", result: .pass, reason: "will_dim_luminance"),
            ]
            state = PanelState(response: VeilResponse(op: .status, displays: idle, checks: checks), config: config)
            state.accessibilityGranted = true
            state.commandLineInstalled = true
            state.idleVeilTimeout = .fifteenMinutes
            state.idleVeilConflictMinutes = 10
            state.idleVeilRecommendedTimeout = IdleVeilPolicy.recommendedShorterTimeout(forSleepMinutes: 10)
        case "degraded":
            let checks = [
                Check(key: "unlock", result: .pass, reason: "single_esc"),
                Check(key: "emergency", result: .na, reason: "needs_input_tap_use_cli_off"),
            ]
            state = PanelState(response: VeilResponse(op: .status, state: .degraded, scope: "all", coverage: .all,
                                                      awake: true, input: .degraded, displays: veiled, checks: checks),
                               config: config)
            state.accessibilityGranted = false
        case "empty":
            // No display at all: the list shows its empty message and the veil button is disabled.
            state = PanelState(response: VeilResponse(op: .status, displays: [], message: "No displays are connected."), config: config)
        case "builtInOnly", "settingsBuiltInOnly":
            state = PanelState(response: VeilResponse(op: .status, displays: [idle[0]]), config: config)
        case "reconciling":
            var changing = veiled
            changing[1].phase = .guard
            changing[2].phase = .guard
            state = PanelState(response: VeilResponse(op: .status, state: .reconciling, scope: "all", coverage: .all,
                                                      awake: true, input: .active, displays: changing), config: config)
        default:
            // A first run: Accessibility not granted yet, no login item, `desk-veil` not linked.
            let checks = [
                Check(id: lcdID, key: "backend.ddc-dim", result: .pass, reason: "will_dim_luminance"),
            ]
            state = PanelState(response: VeilResponse(op: .status, displays: idle, checks: checks), config: config)
            state.accessibilityGranted = false
            state.commandLineInstalled = false
        }
        // Fixed values. A preview never asks the system about login items or looks for the command.
        state.launchAtLoginAvailable = true
        state.launchAtLogin = scene != "idle" && scene != "empty"
        state.commandLineInstallAvailable = true
        state.updateChannel = .release
        state.canCheckForUpdates = true
        state.automaticUpdates = true
        if scene != "conflict" && scene != "settingsConflict" {
            state.idleVeilTimeout = (scene == "idle" || scene.hasPrefix("settings")) ? .fiveMinutes : .off
        }
        state.idleVeilPauseDuringMedia = true
        return state
    }

    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var snapshotOutput: String? {
        guard let output = environment[AppIdentity.outputEnvKey], !output.isEmpty else { return nil }
        return output
    }

    private static func makeWindow(scene: String) -> NSWindow {
        if scene.hasPrefix("indicator") {
            let content = StatusBadgeView()
            content.update(text: UIStrings.statusIndicatorText(phase: .active), dotColor: .systemGreen,
                           expanded: scene == "indicator")
            let size = content.badgeSize
            let host = NSView(frame: CGRect(origin: .zero, size: CGSize(width: size.width + 24, height: size.height + 24)))
            content.frame = CGRect(x: 12, y: 12, width: size.width, height: size.height)
            host.addSubview(content)
            let window = NSWindow(
                contentRect: host.frame,
                styleMask: snapshotOutput == nil ? [.titled, .closable] : [.borderless],
                backing: .buffered, defer: false
            )
            window.title = "DeskVeil preview: \(scene)"
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            window.contentView = host
            if let appearance = NSApp.appearance { window.appearance = appearance }
            return window
        }
        let model = PanelModel(state: state(for: scene))
        model.showingSettings = scene.hasPrefix("settings")
        let hosting = NSHostingView(rootView: PanelView(model: model))
        let size = hosting.fittingSize
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: snapshotOutput == nil ? [.titled, .closable] : [.borderless],
            backing: .buffered, defer: false
        )
        window.title = "DeskVeil preview: \(scene)"
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setContentSize(size)
        if let appearance = NSApp.appearance { window.appearance = appearance }
        return window
    }

    /// Starts the preview. A snapshot run writes `<output>.png` and exits; a live run shows one window.
    static func run(delegate: NSWindowDelegate) -> NSWindow {
        let scene = environment[AppIdentity.sceneEnvKey].flatMap { all.contains($0) ? $0 : nil } ?? "idle"
        NSApp.appearance = NSAppearance(named: environment[AppIdentity.darkEnvKey] == "1" ? .darkAqua : .aqua)
        let window = makeWindow(scene: scene)

        if let output = snapshotOutput {
            // The window is never visible and never takes focus or clicks from the person at the keyboard.
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.orderBack(nil)
            // WHY: `open -W` waits for this process, so a stuck render must not leave it running.
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                let saved = snapshot(window, to: output + ".png")
                exit(saved ? 0 : 1)
            }
        } else {
            window.delegate = delegate
            window.center()
            window.orderFrontRegardless()
            watchLease()
        }
        return window
    }

    private static func snapshot(_ window: NSWindow, to path: String) -> Bool {
        guard let view = window.contentView else { return false }
        window.layoutIfNeeded()
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }

    /// Quits when the watcher stops refreshing the lease file, so a killed watcher leaves no preview behind.
    /// One `stat` per second while a live preview is open.
    private static func watchLease() {
        guard let lease = environment[AppIdentity.leaseEnvKey], !lease.isEmpty else { return }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            let modified = (try? FileManager.default.attributesOfItem(atPath: lease))?[.modificationDate] as? Date
            if modified.map({ $0.timeIntervalSinceNow < -15 }) ?? true {
                MainActor.assumeIsolated { NSApp.terminate(nil) }
            }
        }
    }
}
