import ServiceManagement

/// The "Start at Login" switch, backed by the system's own login item list (System Settings, General,
/// Login Items). Nothing is installed: the app registers and unregisters itself.
///
/// Only the installed app calls this. A preview or a copy on a disk image would register the wrong bundle.
@MainActor
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Returns what the system reports afterwards, which is the truth even when the call threw.
    static func set(_ enabled: Bool) -> (isEnabled: Bool, failed: Bool) {
        var failed = false
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            failed = true
        }
        return (isEnabled, failed && isEnabled != enabled)
    }
}
