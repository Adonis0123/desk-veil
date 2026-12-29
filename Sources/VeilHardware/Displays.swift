import CoreGraphics
import Foundation
import IOKit
import VeilCore

/// Enumerates connected displays through CoreGraphics alone, so the headless CLI never needs AppKit.
public struct DisplayQueryError: Error, Equatable, Sendable {
    /// The CoreGraphics result code, or -1 when the list kept changing between calls.
    public let code: Int32
}

/// Enumerates connected displays through CoreGraphics alone, so the headless CLI never needs AppKit.
public enum DisplayInventory {
    private typealias ListQuery = (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError

    /// Asks for the count first and sizes the buffer from it, so no number of displays is cut off. A failed
    /// call is reported as a failure, never as an empty list.
    private static func list(_ query: ListQuery) -> Result<[CGDirectDisplayID], DisplayQueryError> {
        for _ in 0..<4 {
            var needed: UInt32 = 0
            var status = query(0, nil, &needed)
            guard status == .success else { return .failure(DisplayQueryError(code: status.rawValue)) }
            if needed == 0 { return .success([]) }
            var ids = [CGDirectDisplayID](repeating: 0, count: Int(needed) + 4)
            var count: UInt32 = 0
            status = query(UInt32(ids.count), &ids, &count)
            guard status == .success else { return .failure(DisplayQueryError(code: status.rawValue)) }
            // A full buffer means displays attached between the two calls. Ask again instead of truncating.
            if Int(count) < ids.count { return .success(Array(ids[0..<Int(count)])) }
        }
        return .failure(DisplayQueryError(code: -1))
    }

    public static func onlineIDs() -> Result<[CGDirectDisplayID], DisplayQueryError> {
        list(CGGetOnlineDisplayList)
    }

    static func infoDictionary(_ id: CGDirectDisplayID) -> [String: Any]? {
        PrivateSymbols.shared.createInfoDictionary?(id)?.takeRetainedValue() as? [String: Any]
    }

    /// The model name in a fixed locale, so identifiers in logs and output do not change with the UI language.
    public static func name(of id: CGDirectDisplayID) -> String {
        if let names = infoDictionary(id)?["DisplayProductName"] as? [String: Any] {
            if let english = names["en_US"] as? String, !english.isEmpty { return english }
            if let first = names.keys.sorted().first, let any = names[first] as? String, !any.isEmpty { return any }
        }
        return CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : ""
    }

    /// The port an external display hangs off, such as `dispext0` (F-11).
    public static func route(of id: CGDirectDisplayID) -> String? {
        guard CGDisplayIsBuiltin(id) == 0 else { return nil }
        return (infoDictionary(id)?["IODisplayLocation"] as? String).flatMap(DisplayRoute.token(fromLocation:))
    }

    /// What connected monitors declare about their panels, from the raw EDID on each port's transport node (F-24).
    /// Identical monitors share an entry, which is harmless: they have the same panel.
    private static func panelTechnologies() -> [EDIDSummary.Identity: PanelTechnology] {
        var result: [EDIDSummary.Identity: PanelTechnology] = [:]
        for name in ["IOPortTransportStateDisplayPort", "IOPortTransportStateHDMI"] {
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let entry = IOIteratorNext(iterator), entry != 0 {
                defer { IOObjectRelease(entry) }
                guard let data = IORegistryEntryCreateCFProperty(entry, "EDID" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? Data, let edid = EDIDSummary([UInt8](data)) else { continue }
                if let technology = edid.technology { result[edid.identity] = technology }
            }
        }
        return result
    }

    public static func raw() -> Result<[RawDisplay], DisplayQueryError> {
        let online: [CGDirectDisplayID]
        let activeSet: Set<CGDirectDisplayID>
        switch (onlineIDs(), list(CGGetActiveDisplayList)) {
        case (.success(let ids), .success(let active)):
            online = ids
            activeSet = Set(active)
        case (.failure(let error), _), (_, .failure(let error)):
            return .failure(error)
        }
        let technologies = panelTechnologies()
        return .success(online.map { id in
            let bounds = CGDisplayBounds(id)
            let mirrored = CGDisplayMirrorsDisplay(id)
            return RawDisplay(
                cgID: id,
                vendor: CGDisplayVendorNumber(id),
                model: CGDisplayModelNumber(id),
                serial: CGDisplaySerialNumber(id),
                name: name(of: id),
                isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                isOnline: CGDisplayIsOnline(id) != 0,
                // A hardware mirror is not in the active list but still shows the picture.
                isActive: activeSet.contains(id) || mirrored != kCGNullDirectDisplay,
                isMain: CGDisplayIsMain(id) != 0,
                mirrorsCGID: mirrored == kCGNullDirectDisplay ? nil : mirrored,
                bounds: DisplayRect(x: bounds.origin.x, y: bounds.origin.y, width: bounds.width, height: bounds.height),
                route: route(of: id),
                technology: technologies[EDIDSummary.Identity(
                    vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id)
                )]
            )
        })
    }

    /// The connected displays, or the failure. `map` is where identical monitors' ports are remembered; only a
    /// caller that passes `remember: true` writes it, so read-only commands leave no file behind.
    public static func reading(overrides: [String: DisplayKind] = [:], map store: DisplayMapStore? = nil,
                               remember: Bool = false) -> InventoryReading {
        switch raw() {
        case .failure(let error):
            return .failed(code: error.code)
        case .success(let displays):
            let known = store?.load() ?? DisplayMap()
            var map = known
            let snapshots = DisplayIdentityResolver.resolve(displays, overrides: overrides, map: &map)
            if remember, map != known { try? store?.save(map) }
            return .displays(snapshots)
        }
    }

    /// Read-only capability summary. It sends no I2C traffic and changes nothing.
    public static func capabilities(of display: DisplaySnapshot) -> DisplayCapabilities {
        // A monitor that cannot be told from its twin gets the cover only: a baseline taken from it could be
        // restored onto the other one.
        guard !display.isAmbiguous else { return DisplayCapabilities() }
        return DisplayCapabilities(
            brightness: DisplayBrightness.canChange(display.cgID),
            gamma: CGDisplayGammaTableCapacity(display.cgID) > 0,
            ddc: !display.isBuiltIn && DDCEndpoint.find(for: display.cgID) != nil
        )
    }

    public static func capabilities(of displays: [DisplaySnapshot]) -> [String: DisplayCapabilities] {
        Dictionary(displays.map { ($0.id, capabilities(of: $0)) }, uniquingKeysWith: { first, _ in first })
    }
}

/// Backlight control through DisplayServices. Works on Apple panels: the built-in display and Apple externals.
public enum DisplayBrightness {
    public static var isAvailable: Bool { PrivateSymbols.shared.hasBrightness }

    public static func canChange(_ id: CGDirectDisplayID) -> Bool {
        guard isAvailable, let canChange = PrivateSymbols.shared.canChangeBrightness else { return false }
        return canChange(id)
    }

    public static func get(_ id: CGDirectDisplayID) -> Float? {
        guard let read = PrivateSymbols.shared.getBrightness else { return nil }
        var value: Float = -1
        guard read(id, &value) == 0, value.isFinite, value >= 0 else { return nil }
        return min(value, 1)
    }

    @discardableResult
    public static func set(_ id: CGDirectDisplayID, to value: Float) -> Bool {
        guard let write = PrivateSymbols.shared.setBrightness else { return false }
        return write(id, max(0, min(1, value))) == 0
    }
}

/// Per-display transfer tables.
///
/// Restores always write the saved table back to one display. `CGDisplayRestoreColorSyncSettings()` is never
/// used: it resets every monitor, including ones another app or Night Shift is managing.
public enum DisplayGamma {
    public static func read(_ id: CGDirectDisplayID) -> GammaTable? {
        let capacity = CGDisplayGammaTableCapacity(id)
        guard capacity > 0, capacity <= UInt32(GammaTable.maximumSamples) else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(capacity))
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(id, capacity, &red, &green, &blue, &count) == .success, count >= 2 else {
            return nil
        }
        let table = GammaTable(
            red: Array(red[0..<Int(count)]), green: Array(green[0..<Int(count)]), blue: Array(blue[0..<Int(count)])
        )
        return table.isValid ? table : nil
    }

    @discardableResult
    public static func write(_ table: GammaTable, to id: CGDirectDisplayID) -> Bool {
        guard table.isValid else { return false }
        return CGSetDisplayTransferByTable(id, UInt32(table.red.count), table.red, table.green, table.blue) == .success
    }

    @discardableResult
    public static func writeZero(to id: CGDirectDisplayID, samples: Int) -> Bool {
        let zeros = [CGGammaValue](repeating: 0, count: max(2, samples))
        return CGSetDisplayTransferByTable(id, UInt32(zeros.count), zeros, zeros, zeros) == .success
    }
}
