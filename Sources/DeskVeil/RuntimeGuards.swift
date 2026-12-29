import AppKit
import Darwin
import Foundation

enum AppIdentity {
    static let bundleID = "io.github.adonis0123.deskveil"
    static let previewBundleID = "io.github.adonis0123.deskveil.preview"
    static let statusItemAutosaveName = "io.github.adonis0123.deskveil.menubar"
    static let reopenNotification = Notification.Name("io.github.adonis0123.deskveil.reopen")
    static let stubEnvKey = "DESKVEIL_STUBS"
    static let sceneEnvKey = "DESKVEIL_DEBUG_SCENE"
    static let darkEnvKey = "DESKVEIL_DEBUG_DARK"
    static let outputEnvKey = "DESKVEIL_PREVIEW_OUTPUT"
    static let leaseEnvKey = "DESKVEIL_PREVIEW_LEASE"
}

enum AppInstallGuard {
    enum InstallIssue: Equatable {
        case readOnlyVolume
        case translocated
    }

    static func detectInstallIssue(bundleURL: URL = Bundle.main.bundleURL) -> InstallIssue? {
        if bundleURL.pathComponents.contains("AppTranslocation") {
            return .translocated
        }
        let isReadOnly = (try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
        return isReadOnly ? .readOnlyVolume : nil
    }

    /// Opened from a disk image or a quarantined download. Permission grants made now would be lost once the
    /// app is moved, so nothing that needs one is offered until it runs from a normal location.
    static var shouldDeferSystemIntegration: Bool {
        detectInstallIssue() != nil
    }

    /// A GUI binary started straight from a shell inherits the terminal's privacy permissions and identity.
    static var isRunningFromBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier?.isEmpty == false
    }
}

/// Keeps the menu bar exclusive to the installed app: a preview never adds a status item and quits when its
/// window closes.
enum PreviewSessionGuard {
    static func isPreviewProcess(
        previewBundleID: String = AppIdentity.previewBundleID,
        stubEnvKey: String? = AppIdentity.stubEnvKey,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        if let stubEnvKey, environment[stubEnvKey] == "1" {
            return true
        }
        // Ad-hoc signed builds carry an extra suffix after the preview identifier.
        return Bundle.main.bundleIdentifier?.hasPrefix(previewBundleID) == true
    }

    static func shouldShowMenuBarIcon(isPreview: Bool) -> Bool {
        !isPreview
    }

    static func shouldTerminateAfterWindowDismiss(
        isLivePreview: Bool,
        isSnapshotRender: Bool,
        hasVisiblePreviewWindow: Bool,
        defaultResult: Bool
    ) -> Bool {
        if isSnapshotRender { return false }
        if isLivePreview { return !hasVisiblePreviewWindow }
        return defaultResult
    }

    /// Tells the preview watcher that the user closed the window. Skipped when the lease is gone, which means
    /// the watcher is rebuilding and will relaunch on its own.
    static func markClosedByUserIfLeased(
        leaseEnvKey: String = AppIdentity.leaseEnvKey,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        guard let lease = environment[leaseEnvKey], !lease.isEmpty,
              FileManager.default.fileExists(atPath: lease) else { return }
        try? "closed\n".write(toFile: lease + ".closed", atomically: true, encoding: .utf8)
    }
}

/// A second launch activates the running app instead of adding a second menu bar icon and a second engine.
enum SingleInstanceGuard {
    static func hasConflictingProductionInstance(
        currentPID: Int32,
        otherPIDs: [Int32],
        isPreview: Bool,
        needsInstallation: Bool
    ) -> Bool {
        guard !isPreview, !needsInstallation else { return false }
        return otherPIDs.contains { $0 != currentPID }
    }

    @MainActor
    static func ensureUniqueOrExit(isPreview: Bool, needsInstallation: Bool) {
        guard !isPreview, !needsInstallation, let bundleID = Bundle.main.bundleIdentifier else { return }
        let currentPID = getpid()
        let activeOthers = {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter { app in
                guard app.processIdentifier != currentPID, !app.isTerminated else { return false }
                if let url = app.bundleURL, AppInstallGuard.detectInstallIssue(bundleURL: url) != nil {
                    return false
                }
                return true
            }
        }
        var others = activeOthers()
        guard hasConflictingProductionInstance(
            currentPID: currentPID,
            otherPIDs: others.map(\.processIdentifier),
            isPreview: isPreview,
            needsInstallation: needsInstallation
        ) else { return }
        // An installer may still be shutting the previous instance down.
        for _ in 0..<10 {
            if others.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.05)
            others = activeOthers()
        }
        if let existing = others.first {
            DistributedNotificationCenter.default().postNotificationName(
                AppIdentity.reopenNotification,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            existing.activate()
            exit(0)
        }
    }
}
