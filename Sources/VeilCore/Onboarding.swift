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
