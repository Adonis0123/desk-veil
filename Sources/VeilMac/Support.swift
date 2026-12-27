import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import VeilProtocol

/// Checks that screen captures still show the desktop while the covers are up.
public enum CaptureProbe {
    /// Mean luma (0...1) of a small capture of each display. Empty without Screen Recording permission, which
    /// is only read here and never requested.
    public static func meanLuma() async -> [CGDirectDisplayID: Double] {
        guard CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else {
            return [:]
        }
        var result: [CGDirectDisplayID: Double] = [:]
        for display in content.displays {
            let configuration = SCStreamConfiguration()
            configuration.width = 96
            configuration.height = 54
            configuration.showsCursor = false
            let filter = SCContentFilter(display: display, excludingWindows: [])
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else {
                continue
            }
            if let luma = luma(of: image) { result[display.displayID] = luma }
        }
        return result
    }

    static func luma(of image: CGImage) -> Double? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var total = 0.0
        for index in 0..<(width * height) {
            let offset = index * 4
            total += 0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1]) + 0.0722 * Double(pixels[offset + 2])
        }
        return total / Double(width * height) / 255
    }

    /// A capture that is not black proves the cover is invisible to it. A black capture proves nothing: the
    /// desktop itself may be dark, so that case is reported as unknown instead of failed.
    public static func verdict(luma: Double?) -> CaptureResult {
        guard let luma else { return .unknown }
        return luma > 0.02 ? .pass : .unknown
    }
}

/// The app's end of the watchdog: starts the headless helper and tells it when a session ends cleanly.
@MainActor
public final class WatchdogLink {
    private let process: Process
    private let input: Pipe
    private var finished = false

    /// Called on the main thread when the helper exits without having been told to. From then on nobody
    /// would put hardware back after a crash.
    public var onUnexpectedExit: (() -> Void)?

    private init(process: Process, input: Pipe) {
        self.process = process
        self.input = input
    }

    public var isAlive: Bool { !finished && process.isRunning }

    private func exited() {
        guard !finished else { return }
        onUnexpectedExit?()
    }

    /// Nil when the helper is missing or does not report ready within two seconds. The helper only says ready
    /// once it is really watching this process, so a nil here means nobody would restore hardware after a crash.
    public static func start(helper: URL) -> WatchdogLink? {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return nil }
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = helper
        process.arguments = ["--watchdog", "--parent-pid", String(getpid())]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }

        var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, 2000) > 0,
              String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).contains("ready") else {
            process.terminate()
            return nil
        }
        let link = WatchdogLink(process: process, input: input)
        process.terminationHandler = { [weak link] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { link?.exited() }
            }
        }
        return link
    }

    /// Ends supervision after the journal has been settled. The helper exits without touching hardware.
    public func finish() {
        guard !finished else { return }
        finished = true
        // A plain write: `FileHandle.write` raises an exception when the helper has already gone.
        _ = "bye\n".withCString { Darwin.write(input.fileHandleForWriting.fileDescriptor, $0, 4) }
        try? input.fileHandleForWriting.close()
    }
}
