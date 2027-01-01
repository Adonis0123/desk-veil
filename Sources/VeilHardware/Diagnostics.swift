import Foundation
import VeilCore
import VeilProtocol

/// Read-only reporting shared by the menu bar app and the CLI. Nothing here prompts or changes hardware.
public enum Diagnostics {
    /// Per-display reports for an idle system: the mode `auto` would choose, and what is still owed.
    public static func idleReports(_ displays: [DisplaySnapshot], journal: RecoveryJournal?) -> [DisplayReport] {
        let capabilities = DisplayInventory.capabilities(of: displays)
        let groups = MirrorResolver.groupByDisplayID(displays)
        var reports = displays.map { display in
            let plan = StrategyResolver.automatic(for: display, caps: capabilities[display.id] ?? DisplayCapabilities())
            let owed = journal?.displays.contains { $0.fingerprint == display.fingerprint && !$0.isEmpty } ?? false
            return DisplayReport(
                id: display.id, name: display.name, kind: display.kind, target: false, online: true,
                group: groups[display.id], phase: owed ? .pending : .idle, mode: plan.mode, optics: .lit,
                capture: .unknown, restore: owed ? .pending : .clean
            )
        }
        reports += offlineReports(journal: journal, online: displays)
        return reports
    }

    /// Displays that are owed a restore but are not connected.
    public static func offlineReports(journal: RecoveryJournal?, online: [DisplaySnapshot]) -> [DisplayReport] {
        let connected = Set(online.map(\.fingerprint))
        return (journal?.displays ?? []).filter { !connected.contains($0.fingerprint) && !$0.isEmpty }.map {
            DisplayReport(
                id: $0.fingerprint.publicID, name: $0.name,
                kind: DisplayClassifier.classify(name: $0.name, isBuiltIn: $0.fingerprint.builtIn, vendor: $0.fingerprint.vendor),
                target: false, online: false, group: nil, phase: .missing, mode: .none, optics: .unknown,
                capture: .unknown, restore: .pending
            )
        }
    }

    public static func capabilityChecks(_ displays: [DisplaySnapshot]) -> [Check] {
        displays.flatMap { display -> [Check] in
            let caps = DisplayInventory.capabilities(of: display)
            return [
                Check(id: display.id, key: "backend.brightness", result: caps.brightness ? .pass : .na,
                      reason: caps.brightness ? "supported" : "no_system_brightness_control"),
                Check(id: display.id, key: "backend.gamma", result: caps.gamma ? .pass : .na,
                      reason: caps.gamma ? "supported" : "no_transfer_table"),
                Check(id: display.id, key: "backend.ddc", result: caps.ddc ? .pass : .na,
                      reason: caps.ddc ? "endpoint_found" : (display.isBuiltIn ? "built_in_display" : "no_endpoint")),
            ]
        }
    }

    /// Checks about this process and this Mac. `subject` names whose permissions were read.
    public static func systemChecks(subject: String) -> [Check] {
        let symbols = PrivateSymbols.shared
        let lockState = SystemSession.current()
        let lockResult: CheckResult = lockState.isLocked ? .fail : (lockState == .unlocked ? .pass : .unknown)
        return [
            Check(key: "session.lock", result: lockResult, reason: lockState.reasonToken),
            Check(key: "\(subject).accessibility", result: PermissionProbe.accessibility ? .pass : .blocked,
                  reason: PermissionProbe.accessibility ? "granted" : "not_granted"),
            Check(key: "\(subject).screen-capture", result: PermissionProbe.screenCapture ? .pass : .unknown,
                  reason: PermissionProbe.screenCapture ? "granted" : "not_granted_self_test_skipped"),
            Check(key: "secure-input", result: PermissionProbe.secureInput ? .fail : .pass,
                  reason: PermissionProbe.secureInput ? "another_app_holds_secure_input" : "off"),
            Check(key: "owner-auth", result: PermissionProbe.ownerAuthentication ? .pass : .na,
                  reason: PermissionProbe.biometry ? "touch_id_available"
                      : (PermissionProbe.ownerAuthentication ? "password_only" : "unavailable")),
            Check(key: "symbols.display-services", result: symbols.hasBrightness ? .pass : .fail,
                  reason: symbols.hasBrightness ? "resolved" : "missing"),
            Check(key: "symbols.keyboard-backlight", result: symbols.hasKeyboardBrightnessClient ? .pass : .fail,
                  reason: symbols.hasKeyboardBrightnessClient ? "resolved" : "missing"),
            Check(key: "symbols.ioavservice", result: symbols.hasDDC ? .pass : .fail,
                  reason: symbols.hasDDC ? "resolved" : "missing"),
            Check(key: "symbols.cursor-visible", result: CursorControl.canReadVisibility ? .pass : .fail,
                  reason: CursorControl.canReadVisibility ? "resolved" : "missing"),
            Check(key: "symbols.cursor-background", result: symbols.hasBackgroundCursor ? .pass : .fail,
                  reason: symbols.hasBackgroundCursor ? "resolved" : "missing"),
            Check(key: "symbols.cover-space", result: symbols.hasCoverSpace ? .pass : .fail,
                  reason: symbols.hasCoverSpace ? "resolved" : "missing"),
            Check(key: "symbols.display-info", result: symbols.createInfoDictionary != nil ? .pass : .fail,
                  reason: symbols.createInfoDictionary != nil ? "resolved" : "missing"),
        ]
    }

    /// What the journal says. `activeSession` is the session a running controller reports as armed: its journal
    /// is in use, not overdue.
    public static func recovery(store: JournalStore, activeSession: String? = nil) -> (state: RecoveryState, journal: RecoveryJournal?) {
        do {
            guard let journal = try store.load(), journal.hasObligations else { return (.clean, nil) }
            if let activeSession, journal.session == activeSession { return (.activeSession, nil) }
            return (.pending, journal)
        } catch {
            return (.unreadable, nil)
        }
    }

    public static func enumerationCheck(code: Int32) -> Check {
        Check(key: "displays.enumeration", result: .fail, reason: code < 0 ? "list_kept_changing" : "cg_error_\(code)")
    }
}
