import CoreGraphics
import Foundation

/// A WindowServer space above every normal one, for the covers.
///
/// macOS draws its permission dialogs in a space of their own, one level below the lock screen. Spaces are
/// ordered before window levels, so no window level lifts a cover above such a dialog (F-27). The covers join a
/// space on that same level instead. Never go higher: a cover on the lock screen's own level could hide it.
@MainActor
public final class CoverSpace {
    private let symbols: PrivateSymbols.Spaces
    private let connection: Int32
    private let id: UInt64

    /// Nil when a symbol is missing or the space did not take its level. Covers then stay in the normal space.
    public init?() {
        guard let symbols = PrivateSymbols.shared.spaces, let mainConnection = PrivateSymbols.shared.mainConnectionID else { return nil }
        let connection = mainConnection()
        let level = symbols.lockScreenLevel - 1
        let id = symbols.create(connection, 1, nil)
        guard id != 0 else { return nil }
        symbols.setLevel(connection, id, level)
        guard symbols.getLevel(connection, id) == level else {
            symbols.destroy(connection, id)
            return nil
        }
        symbols.show(connection, [NSNumber(value: id)] as CFArray)
        self.symbols = symbols
        self.connection = connection
        self.id = id
    }

    /// Moves an ordered-in window here. The call reports nothing usable; check `isOnScreen` afterwards.
    public func add(windowNumber: Int) {
        symbols.addWindows(connection, [NSNumber(value: windowNumber)] as CFArray, [NSNumber(value: id)] as CFArray)
    }

    /// Whether WindowServer draws the window. It learns of a new window only when the run loop turns, so asking
    /// in the same turn as the order-in always says no.
    public static func isOnScreen(windowNumber: Int) -> Bool {
        guard let number = CGWindowID(exactly: windowNumber),
              let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], number) as? [[String: Any]] else { return false }
        return info.contains {
            $0[kCGWindowNumber as String] as? Int == windowNumber && $0[kCGWindowIsOnscreen as String] as? Bool == true
        }
    }
}
