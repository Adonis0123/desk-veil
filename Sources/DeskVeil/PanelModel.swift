import Combine
import Foundation
import VeilCore
import VeilMac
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
        var isProtected: Bool
    }

    /// An external monitor whose panel type the owner can set.
    struct KindChoice: Equatable, Identifiable {
        var id: String
        var name: String
        var current: DisplayKind
        /// Nil while DeskVeil decides by itself.
        var chosen: DisplayKind?
    }

    var phase: Phase = .idle
    var kindChoices: [KindChoice] = []
    var rows: [Row] = []
    var hasExternalDisplay = false
    var hotkey = Hotkey.standard.display
    /// False when pressing the shortcut does nothing, as far as DeskVeil can tell.
    var hotkeyRegistered = true
    /// The reason is another app holding the keys, not a registration the system refused.
    var hotkeyIsHeldByAnotherApp = false
    /// The shortcut works, but macOS uses the same keys. A hint in its settings row, not something to act on.
    var hotkeyIsMacOSShortcut = false
    var requireAuth = false
    var ownerAuthAvailable = true
    var dimExternalLCD = true
    var restExternalDisplays = false
    var showVeilIndicator = true
    var uiLanguage: UILanguage = .system
    var idleVeilTimeout: IdleVeilTimeout = .off
    var idleVeilPauseDuringMedia = true
    var idleVeilMediaPauseLimit: MediaPauseLimit = .oneHour
    var idleVeilConflictMinutes: Int?
    var idleVeilRecommendedTimeout: IdleVeilTimeout?
    var idleVeilMediaHolder: String?
    var accessibilityGranted = true
    var needsInstallation = false
    var launchAtLogin = false
    /// False in a preview and in a copy that is not installed: neither may register a login item.
    var launchAtLoginAvailable = false
    /// Whether `desk-veil` is reachable from a shell. True until the installed app has looked.
    var commandLineInstalled = true
    var commandLineInstallAvailable = false
    var appVersion = "0.1.8"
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
        if needsInstallation { return UIStrings.t("Not Installed", "未安装") }
        if phase == .idle, displayListFailed { return UIStrings.t("Unavailable", "不可用") }
        return switch phase {
        case .idle: UIStrings.t("Ready", "就绪")
        case .active: UIStrings.t("Veiled", "护屏中")
        case .degraded: UIStrings.t("Input Open", "未屏蔽键鼠")
        case .reconciling: UIStrings.t("Updating", "更新中")
        }
    }

    var isVeiled: Bool { phase != .idle }

    var hasSettingsAttention: Bool {
        updateReadyVersion != nil || updateAvailableVersion != nil || !hotkeyRegistered
    }

    /// Keycap displayed on the hero button: toggle shortcut when idle, Esc (or fallback) when veiled.
    var heroKeycap: String? {
        if isVeiled {
            if escapeReveals { return "Esc" }
            return hotkeyRegistered ? hotkey : nil
        }
        return hotkeyRegistered ? hotkey : nil
    }

    /// Compact single-line footer hint naming only reveal paths that work right now.
    var footerHint: String {
        let emergencyReady = isVeiled ? emergencyAvailable : accessibilityGranted
        if isVeiled {
            if escapeReveals {
                return sessionRequiresAuth
                    ? UIStrings.t("Esc + Touch ID to reveal · 8×⌘ emergency", "按 Esc 验证恢复 · 连按 8 次 ⌘ 急退")
                    : (emergencyReady
                       ? UIStrings.t("Esc to reveal · 8×⌘ emergency", "按 Esc 恢复 · 连按 8 次 ⌘ 急退")
                       : UIStrings.t("Esc to reveal · CLI: desk-veil off", "按 Esc 恢复 · 终端 desk-veil off"))
            }
            return UIStrings.t("Reveal via Terminal: desk-veil off", "在终端运行 desk-veil off 恢复")
        }
        return emergencyReady
            ? UIStrings.t("Esc reveals · 8×⌘ emergency · AI stays active", "按 Esc 恢复 · 连按 8 次 ⌘ 急退 · 不影响 AI")
            : UIStrings.t("Esc reveals · CLI: desk-veil off · AI stays active", "按 Esc 恢复 · 终端 desk-veil off · 不影响 AI")
    }

    static func modeLabel(_ mode: AppliedMode, kind: DisplayKind, ddcDimmed: Bool, willRest: Bool) -> String {
        switch mode {
        case .none:
            return UIStrings.t("Not covered", "未覆盖")
        case .brightness:
            return UIStrings.t("Backlight off + cover", "关闭背光 + 黑罩")
        case .overlay, .gamma:
            if willRest {
                return UIStrings.t("Cover, standby after 5 min", "纯黑遮罩，5 分钟后待机")
            }
            if mode == .gamma {
                // An OLED under the cover alone still shows the pointer and the privacy dot (F-31).
                return kind == .oled ? UIStrings.t("Black pixels (OLED off)", "纯黑关像素")
                    : UIStrings.t("Zero gamma + cover", "零伽马 + 黑罩")
            }
            if ddcDimmed {
                return UIStrings.t("Min backlight (DDC) + cover", "最低背光 + 黑罩")
            }
            return UIStrings.t("Black cover", "纯黑遮罩")
        case .ddcStandby:
            return UIStrings.t("Monitor standby + cover", "显示器待机 + 黑罩")
        }
    }

    static func kindLabel(_ kind: DisplayKind) -> String {
        switch kind {
        case .builtIn: UIStrings.t("Built-in", "内建屏")
        case .oled: "OLED"
        case .lcd: "LCD"
        case .virtual: UIStrings.t("Virtual", "虚拟屏")
        case .unknown: UIStrings.t("External", "外接屏")
        }
    }

    private static func localizeEngineMessage(_ message: String?) -> String? {
        guard let message else { return nil }
        guard UIStrings.isChinese else { return message }
        switch message {
        case "macOS locked, so DeskVeil revealed automatically.":
            return "系统已锁屏，DeskVeil 已自动恢复显示。"
        case "The display went to sleep, so DeskVeil revealed automatically.":
            return "显示器已休眠，DeskVeil 已自动恢复显示。"
        case "Switched away from your macOS session, so DeskVeil revealed automatically.":
            return "已切换系统会话，DeskVeil 已自动恢复显示。"
        case "The Mac is locked. Unlock it first; DeskVeil only veils an unlocked session.":
            return "当前处于锁屏状态，请先解锁再开启黑屏护屏。"
        case "No displays are connected.":
            return "未检测到已连接的显示器。"
        case "The display list could not be read.":
            return "暂时无法读取显示器列表。"
        case "Displays are veiled, but physical input is not blocked. Grant Accessibility to DeskVeil.":
            return "屏幕已遮黑，但尚未授权辅助功能，物理键鼠未屏蔽。"
        default:
            return message
        }
    }

    /// `fault` is the reason of the display's failed `backend` check, if it has one.
    private static func row(_ display: DisplayReport, veiled: Bool, fault: String?, ddcDimmed: Bool, willRest: Bool) -> Row {
        let name = display.name.isEmpty ? UIStrings.t("Unnamed Display", "未命名显示器") : display.name
        let status: String
        var warning = false
        var protected = false
        if !display.online {
            status = UIStrings.t("Restore pending", "重连后恢复")
            warning = true
        } else if display.restore == .pending {
            status = UIStrings.t("Restore pending", "待恢复")
            warning = true
        } else if !veiled {
            status = Self.kindLabel(display.kind)
        } else if !display.target {
            status = UIStrings.t("Unveiled", "未遮黑")
            warning = true
        } else {
            switch display.phase {
            case .fault:
                status = fault == "cover_missing"
                    ? UIStrings.t("No cover", "未覆盖")
                    : UIStrings.t("Cover only", "仅黑罩")
                warning = true
            case .guard, .applying:
                status = UIStrings.t("Veiling…", "黑屏中")
            case .auth:
                status = UIStrings.t("Unlocking", "验证中")
            default:
                protected = true
                switch display.optics {
                case .black:
                    status = UIStrings.t("Black", "已熄光")
                case .standby:
                    status = UIStrings.t("Standby", "已待机")
                case .contentOnly:
                    status = ddcDimmed
                        ? UIStrings.t("Dimmed", "最低背光")
                        : UIStrings.t("Covered", "已遮黑")
                case .lit, .unknown:
                    status = UIStrings.t("Covered", "已遮黑")
                }
            }
        }
        let detail = Self.modeLabel(display.mode, kind: display.kind, ddcDimmed: ddcDimmed, willRest: willRest)
        return Row(
            id: display.id,
            name: name,
            symbol: display.kind == .builtIn ? "laptopcomputer" : "display",
            detail: detail,
            status: status,
            isWarning: warning,
            isProtected: protected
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
            let ddcDimmed = response.checks.contains {
                $0.id == display.id && $0.key == "backend.ddc-dim" && $0.result == .pass
            }
            let willRest = response.checks.contains { $0.id == display.id && $0.key == "backend.ddc-rest" && $0.result == .pass }
            return Self.row(display, veiled: veiled, fault: fault, ddcDimmed: ddcDimmed, willRest: willRest)
        }
        kindChoices = response.displays.filter { $0.online && $0.kind != .builtIn }.map {
            KindChoice(id: $0.id, name: $0.name.isEmpty ? UIStrings.t("Unnamed Display", "未命名显示器") : $0.name,
                       current: $0.kind, chosen: config.kinds[$0.id])
        }
        displayListFailed = response.checks.contains { $0.key == "displays.enumeration" && $0.result == .fail }
        let toggleKey = response.checks.first { $0.key == "toggle.key" }
        hotkeyRegistered = toggleKey.map { $0.result == .pass } ?? true
        hotkeyIsHeldByAnotherApp = toggleKey?.reason == HotkeyStanding.Fault.heldByAnotherApp.rawValue
        hasExternalDisplay = response.displays.contains { $0.online && $0.kind != .builtIn }
        hotkey = config.hotkey.display
        requireAuth = config.requireAuth
        dimExternalLCD = config.dimExternalLCD
        restExternalDisplays = config.restExternalDisplays
        showVeilIndicator = config.showVeilIndicator
        uiLanguage = config.uiLanguage
        idleVeilTimeout = config.idleVeil.timeout
        idleVeilPauseDuringMedia = config.idleVeil.pauseDuringMedia
        idleVeilMediaPauseLimit = config.idleVeil.mediaPauseLimit
        let unlock = response.checks.first { $0.key == "unlock" }
        sessionRequiresAuth = veiled ? unlock?.reason == "esc_then_owner_auth" : config.requireAuth
        escapeReveals = unlock.map { $0.result == .pass } ?? true
        emergencyAvailable = response.checks.first { $0.key == "emergency" }.map { $0.result == .pass } ?? true
        if response.state == .pending {
            notice = UIStrings.t(
                "A display still needs its original brightness restored when it reconnects.",
                "有显示器待重连后自动恢复原亮度。"
            )
        } else if !(phase == .idle && response.displays.isEmpty) && !displayListFailed {
            notice = Self.localizeEngineMessage(response.message)
        }
    }
}

/// The panel's observable state and the actions it can request. It holds no engine reference: the app
/// delegate wires the closures, and previews leave them empty.
@MainActor
final class PanelModel: ObservableObject {
    @Published var state: PanelState
    @Published var showingSettings = false

    var toggleVeil: () -> Void = {}
    var setRequireAuth: (Bool) -> Void = { _ in }
    var setDimExternalLCD: (Bool) -> Void = { _ in }
    var setRestExternalDisplays: (Bool) -> Void = { _ in }
    var setDisplayKind: (String, DisplayKind?) -> Void = { _, _ in }
    var setMediaPauseLimit: (MediaPauseLimit) -> Void = { _ in }
    var setShowVeilIndicator: (Bool) -> Void = { _ in }
    var setUILanguage: (UILanguage) -> Void = { _ in }
    var setIdleVeilTimeout: (IdleVeilTimeout) -> Void = { _ in }
    var setIdleVeilPauseDuringMedia: (Bool) -> Void = { _ in }
    var setHotkey: (Hotkey) -> Void = { _ in }
    var settingsShown: () -> Void = {}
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
