import Foundation

public enum StorageError: Error, Equatable, Sendable {
    case io(String)
    /// The file exists but could not be read. It says nothing about what the file holds.
    case unreadable(String)
}

/// Owner-only files: directory `0700`, files `0600`, written through a synced temporary file and a rename.
public enum OwnerOnlyFile {
    public static func ensureDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        guard chmod(directory.path, 0o700) == 0 else {
            throw StorageError.io("chmod \(directory.lastPathComponent): errno \(errno)")
        }
    }

    public static func write(_ data: Data, to file: URL) throws {
        let directory = file.deletingLastPathComponent()
        try ensureDirectory(directory)
        let temporary = directory.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { throw StorageError.io("open temporary: errno \(errno)") }
        var failure: String?
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 {
                    failure = "write: errno \(errno)"
                    return
                }
                offset += written
            }
        }
        // WHY: The journal must be on disk before any hardware changes, or a crash leaves nothing to restore from.
        if failure == nil, fsync(descriptor) != 0 { failure = "fsync: errno \(errno)" }
        close(descriptor)
        if failure == nil, rename(temporary.path, file.path) != 0 { failure = "rename: errno \(errno)" }
        if let failure {
            unlink(temporary.path)
            throw StorageError.io(failure)
        }
        let directoryDescriptor = open(directory.path, O_RDONLY)
        if directoryDescriptor >= 0 {
            fsync(directoryDescriptor)
            close(directoryDescriptor)
        }
    }

    /// Nil only when there is no such file. Every other failure throws: a file that cannot be read is not a
    /// missing file, and a caller that took it for one could overwrite the only record of an unrestored display.
    public static func read(_ file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            let underlying = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
            if underlying?.domain == NSPOSIXErrorDomain, underlying?.code == Int(ENOENT) { return nil }
            throw StorageError.unreadable("read \(file.lastPathComponent): \((error as NSError).code)")
        }
    }

    /// A file that is already gone counts as removed. Any other failure throws.
    public static func remove(_ file: URL) throws {
        guard unlink(file.path) != 0 else { return }
        let code = errno
        guard code == ENOENT else { throw StorageError.io("unlink \(file.lastPathComponent): errno \(code)") }
    }

    public static func permissions(of url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }
}

/// Where DeskVeil keeps its state. Tests and previews pass their own root.
public struct VeilPaths: Sendable {
    public static let homeOverrideKey = "DESKVEIL_HOME"

    public var root: URL

    public init(root: URL) {
        self.root = root
    }

    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment) -> VeilPaths {
        if let override = environment[homeOverrideKey], !override.isEmpty {
            return VeilPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return VeilPaths(root: base.appendingPathComponent("DeskVeil", isDirectory: true))
    }

    public var recovery: URL { root.appendingPathComponent("recovery.json") }
    public var config: URL { root.appendingPathComponent("config.json") }
    public var displayMap: URL { root.appendingPathComponent("display-map.json") }
    public var socket: URL { root.appendingPathComponent("control.sock") }
}
