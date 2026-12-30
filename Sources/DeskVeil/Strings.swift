import Foundation
import VeilCore

/// Lightweight bilingual strings (`zh-Hans` / `en`) supporting a user preference or macOS preferred language.
/// Preview runs can pin a language via `DESKVEIL_PREVIEW_LANG=en|zh` for deterministic screenshots.
enum UIStrings {
    nonisolated(unsafe) static var preference: UILanguage = .system

    static var isChinese: Bool {
        if let override = ProcessInfo.processInfo.environment["DESKVEIL_PREVIEW_LANG"]?.lowercased() {
            if override.hasPrefix("zh") { return true }
            if override.hasPrefix("en") { return false }
        }
        switch preference {
        case .zhHans: return true
        case .en: return false
        case .system: return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
        }
    }

    static func t(_ en: String, _ zh: String) -> String {
        isChinese ? zh : en
    }

    static func languageLabel(_ language: UILanguage) -> String {
        switch language {
        case .system: t("System", "跟随系统")
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }

    static func timeoutLabel(_ timeout: IdleVeilTimeout) -> String {
        switch timeout {
        case .off: t("Off", "关闭")
        case .oneMinute: t("1 min", "1 分钟")
        case .twoMinutes: t("2 min", "2 分钟")
        case .threeMinutes: t("3 min", "3 分钟")
        case .fiveMinutes: t("5 min", "5 分钟")
        case .tenMinutes: t("10 min", "10 分钟")
        case .fifteenMinutes: t("15 min", "15 分钟")
        case .thirtyMinutes: t("30 min", "30 分钟")
        }
    }

    static func useShorterTimeoutLabel(_ timeout: IdleVeilTimeout) -> String {
        t("Use \(timeoutLabel(timeout))", "改用 \(timeoutLabel(timeout))")
    }

    static func sleepConflictWarning(minutes: Int, hasRecommendation: Bool) -> String {
        if hasRecommendation {
            return t(
                "macOS sleeps in \(minutes) min, before Auto-Veil.",
                "系统 \(minutes) 分钟后锁屏，建议缩短"
            )
        }
        return t(
            "macOS sleeps in \(minutes) min. Raise Display Sleep in System Settings.",
            "系统 \(minutes) 分钟即息屏，请调长系统息屏时间"
        )
    }

    static func mediaPausedNotice(holder: String, limit: MediaPauseLimit) -> String {
        guard limit != .unlimited else {
            return t("Paused while \(holder) keeps the display awake", "\(holder) 活跃中，已暂停自动黑屏")
        }
        return t("Paused by \(holder), \(mediaLimitLabel(limit)) at most", "\(holder) 活跃中，最多暂停 \(mediaLimitLabel(limit))")
    }

    static func mediaLimitLabel(_ limit: MediaPauseLimit) -> String {
        switch limit {
        case .thirtyMinutes: t("30 min", "30 分钟")
        case .oneHour: t("1 hour", "1 小时")
        case .twoHours: t("2 hours", "2 小时")
        case .unlimited: t("No limit", "不限")
        }
    }

    static func statusIndicatorText(phase: PanelState.Phase) -> String {
        switch phase {
        case .active: t("DeskVeil · Veiled", "DeskVeil · 护屏中")
        case .degraded: t("DeskVeil · Input Open", "DeskVeil · 未屏蔽键鼠")
        case .reconciling: t("DeskVeil · Updating", "DeskVeil · 更新中")
        case .idle: t("DeskVeil · Ready", "DeskVeil · 就绪")
        }
    }

    static var statusIndicatorOpenHint: String { t("Click for settings, drag to move", "点击打开设置，左右拖动可移位") }
    static var statusIndicatorCloseHint: String { t("Hide until the next veil", "本次护屏不再显示") }

    static func statusItemTooltip(phase: PanelState.Phase) -> String {
        switch phase {
        case .idle: t("DeskVeil — Ready", "DeskVeil — 就绪")
        case .active: t("DeskVeil — Veiled (click to open)", "DeskVeil — 护屏中（点击打开）")
        case .degraded: t("DeskVeil — Input Open", "DeskVeil — 未屏蔽键鼠")
        case .reconciling: t("DeskVeil — Updating", "DeskVeil — 更新中")
        }
    }
}
