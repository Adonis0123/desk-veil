import AppKit
import CoreGraphics
import VeilHardware

/// Fills its bounds with opaque sRGB black while reporting itself as non-opaque.
final class BlackFillView: NSView {
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        // `.copy` writes the black pixels outright instead of blending them over a clear backing store.
        context.setBlendMode(.copy)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(bounds)
    }
}

final class CoverPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One black cover per drawable surface.
///
/// The window surface is deliberately non-opaque. With an opaque `sharingType = .none` window, WindowServer
/// stops compositing everything underneath it on external displays, and screen captures of that display come
/// back pure black. A non-opaque surface filled with black looks identical on the panel and leaves captures
/// showing the live desktop.
@MainActor
public final class CoverCoordinator {
    private var panels: [CGDirectDisplayID: CoverPanel] = [:]
    private var absorbsMouse = false
    /// Lifts the covers above system permission dialogs (F-27). Nil leaves them at the shielding level alone.
    private lazy var space = CoverSpace()

    public init() {}

    /// The displays that carry a cover window that is on screen right now.
    public var coveredIDs: Set<CGDirectDisplayID> { Set(panels.filter { $0.value.isVisible }.keys) }

    /// Cocoa's global frame for a display. Built from CoreGraphics bounds because `NSScreen.screens` lags a
    /// hotplug by a run-loop turn, and a new display must be covered before that.
    static func cocoaFrame(of id: CGDirectDisplayID) -> CGRect {
        let bounds = CGDisplayBounds(id)
        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(x: bounds.origin.x, y: primaryHeight - bounds.origin.y - bounds.height,
                      width: bounds.width, height: bounds.height)
    }

    private func makePanel(frame: CGRect) -> CoverPanel {
        let panel = CoverPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.contentView = BlackFillView(frame: CGRect(origin: .zero, size: frame.size))
        panel.sharingType = .none
        panel.ignoresMouseEvents = !absorbsMouse
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        return panel
    }

    private func installPanel(id: CGDirectDisplayID, frame: CGRect) {
        let panel = makePanel(frame: frame)
        panel.orderFrontRegardless()
        panels[id] = panel
        guard let space else { return }
        space.add(windowNumber: panel.windowNumber)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, let panel, self.panels[id] === panel else { return }
                self.replaceIfLost(panel, on: id)
            }
        }
    }

    /// A cover the raised space does not show protects nothing. A plain one at the shielding level takes over.
    private func replaceIfLost(_ panel: CoverPanel, on id: CGDirectDisplayID) {
        guard !CoverSpace.isOnScreen(windowNumber: panel.windowNumber) else { return }
        let plain = makePanel(frame: panel.frame)
        plain.orderFrontRegardless()
        panels[id] = plain
        panel.orderOut(nil)
    }

    /// Makes the covers match `targets`: adds missing ones, drops the rest and refits every frame.
    ///
    /// A display without a usable frame gets no cover and is dropped from `coveredIDs`, which is what status
    /// reports are built from. A cover that cannot be fitted is never counted as protection.
    public func sync(_ targets: Set<CGDirectDisplayID>) {
        for (id, panel) in panels where !targets.contains(id) {
            panel.orderOut(nil)
            panels[id] = nil
        }
        for id in targets {
            let frame = Self.cocoaFrame(of: id)
            guard frame.width > 0, frame.height > 0 else {
                panels[id]?.orderOut(nil)
                panels[id] = nil
                continue
            }
            if let panel = panels[id] {
                if panel.frame != frame { panel.setFrame(frame, display: true) }
                panel.orderFrontRegardless()
            } else {
                installPanel(id: id, frame: frame)
            }
        }
    }

    public func removeAll() {
        sync([])
    }

    /// While the owner authenticates, covers swallow clicks so none reach the apps underneath.
    public func setAbsorbsMouse(_ absorbs: Bool) {
        absorbsMouse = absorbs
        for panel in panels.values { panel.ignoresMouseEvents = !absorbs }
    }
}
