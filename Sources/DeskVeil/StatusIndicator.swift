import AppKit
import CoreGraphics

/// Click-through, non-activating status pill shown only on covered displays while DeskVeil is active.
///
/// Window-level physics:
/// - Placed at `.statusBar` (below `CoverCoordinator`'s `CGShieldingWindowLevel`), so physical displays
///   covered by DeskVeil stay 100% pure black and never reveal this badge.
/// - Keeps default `.readOnly` sharing so remote desktop clients (which exclude `sharingType = .none`
///   black covers) clearly show whether DeskVeil is currently protecting the physical monitors.
/// - Sets `ignoresMouseEvents = true` and `.nonactivatingPanel` so remote clicks and AI automation pass
///   through untouched.
@MainActor
final class VeilStatusIndicator {
    private final class PassivePillPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct Entry {
        var panel: PassivePillPanel
        var dot: NSView
        var label: NSTextField
    }

    private var entries: [CGDirectDisplayID: Entry] = [:]

    func sync(enabled: Bool, phase: PanelState.Phase, coveredDisplayIDs: Set<CGDirectDisplayID>) {
        guard enabled, phase != .idle, !coveredDisplayIDs.isEmpty else {
            hideAll()
            return
        }

        let targetScreens: [(CGDirectDisplayID, NSScreen)] = NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let id = CGDirectDisplayID(number.uint32Value)
            return coveredDisplayIDs.contains(id) ? (id, screen) : nil
        }

        let activeIDs = Set(targetScreens.map(\.0))
        for (id, entry) in entries where !activeIDs.contains(id) {
            entry.panel.orderOut(nil)
            entries[id] = nil
        }

        let text = UIStrings.statusIndicatorText(phase: phase)
        let dotColor: NSColor = switch phase {
        case .active: .systemGreen
        case .degraded: .systemOrange
        case .reconciling: .systemBlue
        case .idle: .secondaryLabelColor
        }

        for (id, screen) in targetScreens {
            let entry = entries[id] ?? makeEntry()
            entry.label.stringValue = text
            entry.dot.layer?.backgroundColor = dotColor.cgColor

            let size = Self.pillSize(for: text)
            let visible = screen.visibleFrame
            let origin = CGPoint(
                x: visible.maxX - size.width - 14,
                y: visible.maxY - size.height - 10
            )
            let frame = CGRect(origin: origin, size: size)
            if entry.panel.frame != frame {
                entry.panel.setFrame(frame, display: true)
            }
            entry.panel.orderFrontRegardless()
            entries[id] = entry
        }
    }

    func hideAll() {
        for entry in entries.values {
            entry.panel.orderOut(nil)
        }
        entries.removeAll()
    }

    static func pillSize(for text: String) -> CGSize {
        let font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let textWidth = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        return CGSize(width: max(124, textWidth + 36), height: 26)
    }

    /// Builds the pill content view. Shared by the live overlay and preview snapshot renderer.
    static func makeContentView(text: String, dotColor: NSColor) -> (NSView, NSView, NSTextField) {
        let container = NSVisualEffectView()
        container.material = .hudWindow
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 13
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 0.5
        container.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = dotColor.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false

        container.addSubview(dot)
        container.addSubview(label)
        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 11),
            dot.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),

            label.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 7),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -11),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return (container, dot, label)
    }

    private func makeEntry() -> Entry {
        let size = Self.pillSize(for: UIStrings.statusIndicatorText(phase: .active))
        let panel = PassivePillPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none

        let (container, dot, label) = Self.makeContentView(
            text: UIStrings.statusIndicatorText(phase: .active),
            dotColor: .systemGreen
        )
        panel.contentView = container
        return Entry(panel: panel, dot: dot, label: label)
    }
}
