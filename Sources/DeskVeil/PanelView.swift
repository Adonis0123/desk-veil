import AppKit
import SwiftUI
import VeilCore

// WHY: `@State` needs the macro plugin that ships only with full Xcode. This alias reaches the same property
// wrapper through SwiftUICore, which builds with the Command Line Tools alone.
typealias ViewState<Value> = SwiftUICore.State<Value>

struct PanelView: View {
    @ObservedObject var model: PanelModel
    @ViewState private var recordingShortcut = false

    static let width: CGFloat = 340

    private var state: PanelState { model.state }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if state.needsInstallation {
                // Nothing here can veil, change a setting or ask for a permission.
                installNotice
                Divider()
                HStack {
                    Spacer()
                    Button("Quit") { model.quit() }.controlSize(.small)
                }
            } else {
                if state.isVeiled, state.phase == .degraded || !state.accessibilityGranted {
                    accessibilityNotice
                } else if !state.accessibilityGranted {
                    accessibilitySetup
                }
                if let notice = state.notice { noticeRow(notice) }
                displays
                primaryButton
                Divider()
                settings
                Divider()
                footer
            }
        }
        .padding(16)
        .frame(width: Self.width, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var statusColor: Color {
        switch state.phase {
        case .idle: .secondary
        case .active: .green
        case .degraded: .orange
        case .reconciling: .blue
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: state.isVeiled ? "eye.slash.fill" : "eye.slash")
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityHidden(true)
                Text("DeskVeil").font(.system(size: 15, weight: .semibold))
                Spacer()
                HStack(spacing: 5) {
                    if state.phase == .reconciling {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                            .accessibilityHidden(true)
                    } else {
                        Circle().fill(statusColor).frame(width: 7, height: 7).accessibilityHidden(true)
                    }
                    Text(state.title).font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(statusColor)
            }
            Text(state.summary)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func noticeRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var installNotice: some View {
        callout(
            symbol: "arrow.down.app",
            title: "Move DeskVeil to Applications",
            text: "It is running from a disk image or the Downloads quarantine. Permissions granted here would not stick."
        )
    }

    private var accessibilityNotice: some View {
        VStack(alignment: .leading, spacing: 8) {
            callout(
                symbol: "exclamationmark.triangle.fill",
                title: "Physical input is not blocked",
                text: "DeskVeil needs Accessibility permission to block the keyboard and pointer while agents keep typing. Until then, \(state.fallbackRevealHint)"
            )
            Button("Open Accessibility Settings") { model.openAccessibilitySettings() }
                .controlSize(.small)
        }
    }

    /// Before a veil, the missing permission is a setup step, not a fault: the displays go black either way.
    private var accessibilitySetup: some View {
        VStack(alignment: .leading, spacing: 8) {
            callout(
                symbol: "hand.raised",
                title: "Optional setup: block physical input",
                text: "Displays still go black, but keys and clicks reach apps behind the cover (including ⌃⌘Q). Grant Accessibility to block desk input while agents keep typing.",
                tint: .accentColor
            )
            Button("Open Accessibility Settings") { model.openAccessibilitySettings() }
                .controlSize(.small)
        }
    }

    private func callout(symbol: String, title: String, text: String, tint: Color = .orange) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var displays: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Displays").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            if state.rows.isEmpty {
                Text("No displays detected. Connect or wake a display, then open this menu again.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(state.rows) { row in
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: row.symbol)
                            .font(.system(size: 15))
                            .frame(width: 22)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Text(row.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(row.status)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(row.isWarning ? Color.orange : Color.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !state.hasExternalDisplay {
                    Text("No external display connected. One that attaches while veiled is covered at once.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var primaryButton: some View {
        Button(action: { model.toggleVeil() }) {
            HStack {
                Text(state.isVeiled ? "Reveal Displays" : "Veil Displays")
                Spacer()
                if state.hotkeyRegistered {
                    Text(state.hotkey).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .buttonStyle(.borderedProminent)
        .disabled(state.rows.isEmpty && !state.isVeiled)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(get: { state.requireAuth }, set: { model.setRequireAuth($0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Require Touch ID to Unlock").font(.system(size: 13))
                    Text(!state.ownerAuthAvailable
                        ? "Unavailable: this Mac has no Touch ID or login password set up."
                        : (state.isVeiled && state.sessionRequiresAuth != state.requireAuth
                            ? "This session was started with its own setting. The switch applies from the next veil."
                            : "Off: a single Esc reveals. On: Esc asks for Touch ID or your password."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!state.ownerAuthAvailable || state.isVeiled)

            if state.launchAtLoginAvailable {
                Toggle(isOn: Binding(get: { state.launchAtLogin }, set: { model.setLaunchAtLogin($0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Start at Login").font(.system(size: 13))
                        Text("Starts quietly in the menu bar when you sign in.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Shortcut").font(.system(size: 13))
                    if !state.hotkeyRegistered {
                        Text("Another app uses \(state.hotkey). Pick a different one.")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                    }
                }
                Spacer()
                if recordingShortcut {
                    ShortcutRecorder { hotkey in
                        if let hotkey { model.setHotkey(hotkey) }
                        recordingShortcut = false
                    }
                    .frame(width: 150, height: 22)
                } else {
                    Text(state.hotkey).font(.system(size: 13, design: .monospaced))
                    Button("Change") { recordingShortcut = true }
                        .controlSize(.small)
                        .disabled(state.isVeiled)
                }
            }

            if state.commandLineInstallAvailable, !state.commandLineInstalled {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Command Line Tool").font(.system(size: 13))
                        Text("Adds desk-veil to your PATH for scripts and SSH.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Install CLI") { model.installCommandLine() }
                        .controlSize(.small)
                }
            }

            updatesSection
        }
    }

    @ViewBuilder
    private var updatesSection: some View {
        if let ready = state.updateReadyVersion {
            VStack(alignment: .leading, spacing: 8) {
                callout(
                    symbol: "arrow.down.circle.fill",
                    title: "Update \(ready) ready",
                    text: "Downloaded and verified. Restart DeskVeil now to finish upgrading.",
                    tint: .accentColor
                )
                Button("Restart to Update") { model.installUpdateNow() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(state.isVeiled)
            }
        } else if state.updateChannel == .release {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(isOn: Binding(get: { state.automaticUpdates }, set: { model.setAutomaticUpdates($0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Automatic Updates").font(.system(size: 13))
                        Text("Downloads verified updates in the background.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Version \(state.appVersion)").font(.system(size: 12)).foregroundStyle(.secondary)
                        if let available = state.updateAvailableVersion {
                            Text("Version \(available) is available.")
                                .font(.system(size: 11)).foregroundStyle(Color.accentColor)
                        }
                    }
                    Spacer()
                    Button(state.updateAvailableVersion != nil ? "Update Now" : "Check for Updates") {
                        model.checkForUpdates()
                    }
                    .controlSize(.small)
                    .disabled(!state.canCheckForUpdates || state.isVeiled)
                }
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Updates · v\(state.appVersion)").font(.system(size: 13))
                    Text(state.updateChannel == .invalid
                         ? "Update verification unavailable. Reinstall a signed release."
                         : "Source build. Install a release build for automatic updates.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Releases") { model.openReleases() }
                    .controlSize(.small)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text(state.emergencyHint)
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Quit") { model.quit() }.controlSize(.small)
        }
    }
}

/// Captures the next key combination. Esc cancels.
struct ShortcutRecorder: NSViewRepresentable {
    var onFinish: (Hotkey?) -> Void

    func makeNSView(context: Context) -> RecorderField {
        let field = RecorderField()
        field.onFinish = onFinish
        return field
    }

    func updateNSView(_ nsView: RecorderField, context: Context) {
        nsView.onFinish = onFinish
    }

    final class RecorderField: NSView {
        var onFinish: ((Hotkey?) -> Void)?
        private let label = NSTextField(labelWithString: "Press shortcut, Esc cancels")

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 5
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: centerXAnchor),
                label.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }

        override func keyDown(with event: NSEvent) {
            if event.keyCode == InputPolicy.escapeKeyCode {
                onFinish?(nil)
                return
            }
            var modifiers: Hotkey.Modifiers = []
            if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
            if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
            if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
            let label = (event.charactersIgnoringModifiers ?? "").uppercased()
            let hotkey = Hotkey(keyCode: event.keyCode, modifiers: modifiers, keyLabel: label)
            // A combination without Control, Option or Command would fire during normal typing.
            guard hotkey.isUsable, label.count == 1, label.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 0xF700 }) else {
                NSSound.beep()
                return
            }
            onFinish?(hotkey)
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            // Command combinations arrive here first and would otherwise trigger menu items.
            guard window?.firstResponder === self, event.type == .keyDown else { return false }
            keyDown(with: event)
            return true
        }
    }
}
