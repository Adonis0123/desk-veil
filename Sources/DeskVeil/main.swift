import AppKit

let isPreview = PreviewSessionGuard.isPreviewProcess()

// WHY: Started straight from a shell, the app would act under the terminal's privacy permissions and could
// not be told apart from it by macOS. It only runs from its bundle, launched through Launch Services.
guard AppInstallGuard.isRunningFromBundle else {
    FileHandle.standardError.write(Data("DeskVeil runs from DeskVeil.app. Use `open DeskVeil.app`, or the `desk-veil` command.\n".utf8))
    exit(64)
}

SingleInstanceGuard.ensureUniqueOrExit(
    isPreview: isPreview,
    needsInstallation: AppInstallGuard.shouldDeferSystemIntegration
)

let application = NSApplication.shared
let delegate = AppDelegate(isPreview: isPreview)
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
