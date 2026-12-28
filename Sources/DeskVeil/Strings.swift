import Foundation
import VeilCore

/// Lightweight bilingual strings (`zh-Hans` / `en`) following the user's macOS preferred language.
/// Preview runs can pin a language via `DESKVEIL_PREVIEW_LANG=en|zh` for deterministic screenshots.
enum UIStrings {
    static var isChinese: Bool {
        if let override = ProcessInfo.processInfo.environment["DESKVEIL_PREVIEW_LANG"]?.lowercased() {
            if override.hasPrefix("zh") { return true }
            if override.hasPrefix("en") { return false }
        }
        return Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true
    }

    static func t(_ en: String, _ zh: String) -> String {
        isChinese ? zh : en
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

    static func sleepConflictWarning(minutes: Int) -> String {
        t(
            "macOS sleeps or locks after \(minutes) min. Pick a shorter time so DeskVeil veils first.",
            "系统 \(minutes) 分钟后会息屏锁屏，请选更短时间"
        )
    }

    static func mediaPausedNotice(holder: String) -> String {
        t("Paused while \(holder) keeps the display awake", "\(holder) 活跃中，已暂停自动黑屏")
    }
}
