import Combine
import Foundation
import VeilCore
import VeilProtocol

/// Everything the menu bar panel shows, as plain values. The live app and the preview scenes both build it
/// from a `VeilResponse`, so a preview renders the same mapping the real panel uses.
struct PanelState: Equatable {
    enum Phase: Equatable {
        case idle
        case active
        case degraded
        case reconciling
    }

    struct Row: Equatable, Identifiable {
        var id: String
        var name: String
        var symbol: String
        var detail: String
        var status: String
        var isWarning: Bool
    }

    var phase: Phase = .idle
    var rows: [Row] = []
    var hasExternalDisplay = false
    var hotkey = Hotkey.standard.display
    var hotkeyRegistered = true
    var requireAuth = false
    var ownerAuthAvailable = true
    var accessibilityGranted = true
    var needsInstallation = false
    var launchAtLogin = false
    /// False in a preview and in a copy that is not installed: neither may register a login item.
    var launchAtLoginAvailable = false
    /// Whether `desk-veil` is reachable from a shell. True until the installed app has looked.
    var commandLineInstalled = true
    var commandLineInstallAvailable = false
    var appVersion = "0.1.0"
    var updateChannel: UpdateChannel = .local
    var canCheckForUpdates = false
    var automaticUpdates = false
    var updateAvailableVersion: String?
    var updateReadyVersion: String?
    var notice: String?
    /// Whether Esc asks for authentication in the running session. `desk-veil on --require-auth` can turn it
    /// on for one session without touching the saved preference, so the two are kept apart.
    var sessionRequiresAuth = false
    /// False when neither the input tap nor the Esc shortcut could be set up.
    var escapeReveals = true
    /// The eight-Command sequence needs the input tap.
    var emergencyAvailable = true
    /// The system would not list the displays. The list is then unknown, not empty.
    var displayListFailed = false

    /// A copy opened from a disk image or a quarantined download: it only explains where it belongs.
    static var installationRequired: PanelState {
        var state = PanelState()
        state.needsInstallation = true
        return state
    }

    var title: String {
        if needsInstallation { return "Not installed" }
        if phase == .idle, displayListFailed { return "Displays unavailable" }
        return switch phase {
        case .idle: "Ready"
        case .active: "Veiled"
        case .degraded: "Veiled, input not blocked"
        case .reconciling: "Updating coverage"
        }
    }

    private var revealHint: String {
        if !escapeReveals {
            // A shortcut that could not be registered is not offered as a way out.
            return hotkeyRegistered
                ? "Esc is not available. Press \(hotkey) or run desk-veil off to reveal."
                : "Esc is not available. Run desk-veil off in Terminal to reveal."
        }
        return sessionRequiresAuth ? "Press Esc, then use Touch ID or your password to reveal." : "Press Esc to reveal."
    }

    var summary: String {
        if needsInstallation { return "Move DeskVeil to the Applications folder and open it from there." }
        return switch phase {
        case .idle:
            displayListFailed
                ? "The display list could not be read, so nothing can be veiled right now."
                : rows.isEmpty
                    ? "No displays detected."
                    : "Displays go black. Your Mac stays unlocked and awake, so agents keep working."
        case .active:
            revealHint
        case .degraded:
            "The displays are black, but the keyboard and pointer still reach your apps."
        case .reconciling:
            "A display changed. New displays are covered first, then checked."
        }
    }

    var isVeiled: Bool { phase != .idle }

    /// Only names a way out that works right now.
    var emergencyHint: String {
        let available = isVeiled ? emergencyAvailable : accessibilityGranted
        return available
            ? "Emergency reveal: press ⌘ 8 times within 4 seconds."
            : "Emergency reveal: run desk-veil off in Terminal."
    }

    var fallbackRevealHint: String {
        switch (escapeReveals, hotkeyRegistered) {
        case (true, true): "Esc and \(hotkey) still reveal."
        case (true, false): "Esc still reveals."
        case (false, true): "\(hotkey) and desk-veil off still reveal."
        case (false, false): "desk-veil off still reveals."
        }
    }

    static func modeLabel(_ mode: AppliedMode) -> String {
        switch mode {
        case .none: "Not covered"
        case .brightness: "Backlight off + black cover"
        case .overlay: "Black cover"
        case .gamma: "Zero gamma + black cover"
        case .ddcStandby: "Monitor standby + black cover"
        }
    }

    static func kindLabel(_ kind: DisplayKind) -> String {
        switch kind {
        case .builtIn: "Built-in"
        case .oled: "OLED"
        case .lcd: "LCD"
        case .virtual: "Virtual"
        case .unknown: "Unknown panel"
        }
    }

    /// `fault` is the reason of the display's failed `backend` check, if it has one.
    private static func row(_ display: DisplayReport, veiled: Bool, fault: String?) -> Row {
        let name = display.name.isEmpty ? "Unnamed display" : display.name
        var status: String
        var warning = false
        if !display.online {
            status = "Disconnected, restore pending"
            warning = true
        } else if display.restore == .pending {
            status = "Restore pending"
            warning = true
        } else if !veiled {
            status = Self.kindLabel(display.kind)
        } else if !display.target {
            status = "Not covered"
            warning = true
        } else {
            switch display.phase {
            case .fault:
                // Without a cover there is nothing to fall back to: the display is showing the desktop.
                status = fault == "cover_missing" ? "Not covered, no cover window" : "Fell back to cover"
                warning = true
            case .guard, .applying:
                status = "Covering"
            case .auth:
                status = "Waiting for you"
            default:
                switch display.optics {
                case .black: status = "Black"
                case .standby: status = "Standby"
                case .contentOnly: status = "Black picture, backlight on"
                case .lit, .unknown: status = "Covered, panel unverified"
                }
            }
        }
        let detail = veiled || display.mode == .none
            ? Self.modeLabel(display.mode)
            : "Will use: " + Self.modeLabel(display.mode).lowercased()
        return Row(
            id: display.id, name: name,
            symbol: display.kind == .builtIn ? "laptopcomputer" : "display",
            detail: detail, status: status, isWarning: warning
        )
    }

    init() {}

    init(response: VeilResponse, config: AppConfig) {
        switch response.state {
        case .active, .auth: phase = .active
        case .degraded: phase = .degraded
        case .arming, .reconciling, .restoring: phase = .reconciling
        case .idle, .pending, .unavailable: phase = .idle
        }
        let veiled = phase != .idle
        rows = response.displays.map { display in
            let fault = response.checks.first { $0.id == display.id && $0.key == "backend" && $0.result == .fail }?.reason
            return Self.row(display, veiled: veiled, fault: fault)
        }
        displayListFailed = response.checks.contains { $0.key == "displays.enumeration" && $0.result == .fail }
        hotkeyRegistered = response.checks.first { $0.key == "toggle.key" }.map { $0.result == .pass } ?? true
        hasExternalDisplay = response.displays.contains { $0.online && $0.kind != .builtIn }
        hotkey = config.hotkey.display
        requireAuth = config.requireAuth
        let unlock = response.checks.first { $0.key == "unlock" }
        sessionRequiresAuth = veiled ? unlock?.reason == "esc_then_owner_auth" : config.requireAuth
        escapeReveals = unlock.map { $0.result == .pass } ?? true
        emergencyAvailable = response.checks.first { $0.key == "emergency" }.map { $0.result == .pass } ?? true
        if response.state == .pending {
            notice = "A display is still owed its original settings. They are restored when it reconnects."
        } else if !(phase == .idle && response.displays.isEmpty) && !displayListFailed {
            // An empty desk is already said by the summary and by the list itself.
            notice = response.message
        }
    }
}

/// The panel's observable state and the actions it can request. It holds no engine reference: the app
/// delegate wires the closures, and previews leave them empty.
@MainActor
final class PanelModel: ObservableObject {
    @Published var state: PanelState

    var toggleVeil: () -> Void = {}
    var setRequireAuth: (Bool) -> Void = { _ in }
    var setHotkey: (Hotkey) -> Void = { _ in }
    var openAccessibilitySettings: () -> Void = {}
    var setLaunchAtLogin: (Bool) -> Void = { _ in }
    var installCommandLine: () -> Void = {}
    var checkForUpdates: () -> Void = {}
    var installUpdateNow: () -> Void = {}
    var setAutomaticUpdates: (Bool) -> Void = { _ in }
    var openReleases: () -> Void = {}
    var quit: () -> Void = {}

    init(state: PanelState = PanelState()) {
        self.state = state
    }
}
