import Foundation

/// Decides whether the panel opens by itself, once, after the first launch.
public enum Onboarding {
    /// `isActive` is false for a background launch (`open -g`, a login item), which must not take focus.
    /// A veiled session is never interrupted either.
    public static func shouldPresent(
        isPreview: Bool, needsInstallation: Bool, hasShown: Bool, isActive: Bool, isVeiled: Bool
    ) -> Bool {
        !isPreview && !needsInstallation && !hasShown && isActive && !isVeiled
    }
}

/// Platform-neutral rectangle in global Cocoa display coordinates (origin bottom-left).
public struct ScreenRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var midX: Double { x + width / 2 }
    public var minY: Double { y }
    public var maxY: Double { y + height }
}

public enum PanelPresentationMode: Equatable, Sendable {
    case popover
    case floatingWindow
}

/// Decides how DeskVeil presents its panel when reopened from Spotlight, Finder, Applications, or Dock.
public enum PanelPresentationPolicy {
    /// Reopening the app must work even while veiled so remote desktop users can inspect state or reveal.
    public static func shouldOpenOnReopen(isPreview: Bool) -> Bool {
        !isPreview
    }

    /// Anchors to the menu bar popover only when idle and the status item is visibly placed in the target
    /// display's right menu bar zone; falls back to a floating window when veiled (remote desktop access),
    /// collapsed behind a menu bar manager (e.g. `<<`), clipped under a notch, or on another display.
    public static func modeForAppLaunch(
        isVeiled: Bool,
        statusButtonFrame: ScreenRect?,
        statusWindowVisible: Bool,
        statusWindowOccludedVisible: Bool,
        statusWindowAlpha: Double,
        targetScreenFrame: ScreenRect?
    ) -> PanelPresentationMode {
        guard !isVeiled,
              let button = statusButtonFrame,
              let screen = targetScreenFrame,
              statusWindowVisible,
              statusWindowOccludedVisible,
              statusWindowAlpha >= 0.5,
              button.width >= 10,
              button.height >= 10 else {
            return .floatingWindow
        }
        let inMenuBarBand = button.maxY <= screen.maxY + 6 && button.minY >= screen.maxY - 60
        let inRightMenuZone = button.minX >= screen.midX - 20 && button.maxX <= screen.maxX + 4
        return (inMenuBarBand && inRightMenuZone) ? .popover : .floatingWindow
    }
}

/// Where the `desk-veil` command is linked from, and how the app links it. The app bundle carries the
/// command in `Contents/Helpers`; a link in a `PATH` directory makes it reachable from a shell.
public enum CommandLineLink {
    public static let commandName = "desk-veil"

    public enum LinkError: Error, Equatable {
        /// Something that is not a symbolic link sits at the location. It is someone else's file.
        case occupied
        case failed(Int32)
    }

    public static func helper(inBundle bundle: URL) -> URL {
        bundle.appendingPathComponent("Contents/Helpers/\(commandName)")
    }

    /// The directories a link is looked for in, most system-wide first.
    public static func searchLocations(home: URL) -> [URL] {
        [
            URL(fileURLWithPath: "/usr/local/bin/\(commandName)"),
            URL(fileURLWithPath: "/opt/homebrew/bin/\(commandName)"),
            installLocation(home: home),
        ]
    }

    /// The one location the app writes to when no system/Homebrew bin directory is writable.
    public static func installLocation(home: URL) -> URL {
        home.appendingPathComponent(".local/bin/\(commandName)")
    }

    /// Prefers a writable directory that is already on standard macOS PATH before falling back to ~/.local/bin.
    public static func preferredInstallLocation(home: URL, isWritableDir: (String) -> Bool) -> URL {
        for dir in ["/usr/local/bin", "/opt/homebrew/bin"] where isWritableDir(dir) {
            return URL(fileURLWithPath: dir).appendingPathComponent(commandName)
        }
        return installLocation(home: home)
    }

    public static func preferredInstallLocation(home: URL, fileManager: FileManager = .default) -> URL {
        preferredInstallLocation(home: home) { path in
            var isDir: ObjCBool = false
            return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue && fileManager.isWritableFile(atPath: path)
        }
    }

    /// The first location that leads to a file that can be run. A dangling link does not count.
    public static func existingLink(in locations: [URL], isRunnable: (URL) -> Bool) -> URL? {
        locations.first(where: isRunnable)
    }

    public static func existingLink(home: URL, fileManager: FileManager = .default) -> URL? {
        existingLink(in: searchLocations(home: home)) { fileManager.isExecutableFile(atPath: $0.path) }
    }

    /// Links `location` to `helper`, creating the directory if needed. An existing symbolic link is replaced
    /// in one `rename`, so the command never disappears in between. A regular file is left alone.
    public static func install(helper: URL, at location: URL, fileManager: FileManager = .default) throws {
        var info = stat()
        if lstat(location.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK {
            throw LinkError.occupied
        }
        let directory = location.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent(".\(commandName).\(UUID().uuidString)")
        guard symlink(helper.path, staged.path) == 0 else { throw LinkError.failed(errno) }
        guard rename(staged.path, location.path) == 0 else {
            let code = errno
            unlink(staged.path)
            throw LinkError.failed(code)
        }
    }

    /// The location as the owner would type it.
    public static func displayPath(_ location: URL, home: URL) -> String {
        let path = location.path
        let prefix = home.path.hasSuffix("/") ? home.path : home.path + "/"
        return path.hasPrefix(prefix) ? "~/" + path.dropFirst(prefix.count) : path
    }

    public static func installedNotice(_ location: URL, home: URL) -> String {
        let directory = displayPath(location.deletingLastPathComponent(), home: home)
        return "Installed \(displayPath(location, home: home)). Add \(directory) to PATH if needed."
    }
}
