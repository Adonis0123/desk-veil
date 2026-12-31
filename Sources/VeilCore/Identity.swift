import Foundation

public enum DisplayKind: String, Codable, Sendable, CaseIterable {
    case builtIn = "BuiltInAppleDisplay"
    case oled = "ExternalOLED"
    case lcd = "ExternalLCD"
    case virtual = "VirtualDisplay"
    case unknown = "Unknown"
}

/// Identity evidence that survives re-attachment. CoreGraphics display IDs are reassigned on hotplug, so they
/// are never used as a recovery target on their own.
public struct DisplayFingerprint: Hashable, Codable, Sendable {
    public var vendor: UInt32
    public var model: UInt32
    public var serial: UInt32
    public var builtIn: Bool
    /// Distinguishes identical monitors that report the same vendor, model and serial.
    public var ordinal: Int

    public init(vendor: UInt32, model: UInt32, serial: UInt32, builtIn: Bool, ordinal: Int = 0) {
        self.vendor = vendor
        self.model = model
        self.serial = serial
        self.builtIn = builtIn
        self.ordinal = ordinal
    }

    public var key: String {
        "\(vendor):\(model):\(serial):\(builtIn ? 1 : 0):\(ordinal)"
    }

    /// Opaque public identifier. The serial number never appears in output, only inside this hash.
    public var publicID: String {
        "d-" + StableHash.hex16(key)
    }
}

public enum StableHash {
    /// FNV-1a 64. `Hasher` is seeded per process, so it cannot produce identifiers that survive a restart.
    public static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    public static func hex16(_ text: String) -> String {
        let raw = String(fnv1a64(text), radix: 16)
        return String(repeating: "0", count: 16 - raw.count) + raw
    }
}

public enum HexText {
    /// ASCII `0-9` and `a-f` only. `Character.isHexDigit` also accepts fullwidth forms, which no identifier
    /// DeskVeil writes ever contains.
    public static func isLowercaseHex(_ text: some StringProtocol) -> Bool {
        text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }
}

public struct DisplayRect: Hashable, Codable, Sendable {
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

    /// The right and bottom edges belong to the neighbouring display, as in CoreGraphics.
    public func contains(x pointX: Double, y pointY: Double) -> Bool {
        pointX >= x && pointX < x + width && pointY >= y && pointY < y + height
    }
}

/// What the system reports for one connected sink before identity resolution.
public struct RawDisplay: Hashable, Sendable {
    public var cgID: UInt32
    public var vendor: UInt32
    public var model: UInt32
    public var serial: UInt32
    public var name: String
    public var isBuiltIn: Bool
    public var isOnline: Bool
    public var isActive: Bool
    public var isMain: Bool
    /// The display this one mirrors, or nil when it is not a mirror.
    public var mirrorsCGID: UInt32?
    public var bounds: DisplayRect
    /// The port the display hangs off, such as `dispext0`. Nil when the system reports none.
    public var route: String?
    /// What the monitor says about its own panel. Nil when its EDID does not say.
    public var technology: PanelTechnology?

    public init(
        cgID: UInt32, vendor: UInt32, model: UInt32, serial: UInt32, name: String,
        isBuiltIn: Bool, isOnline: Bool = true, isActive: Bool = true, isMain: Bool = false,
        mirrorsCGID: UInt32? = nil, bounds: DisplayRect = DisplayRect(x: 0, y: 0, width: 0, height: 0),
        route: String? = nil, technology: PanelTechnology? = nil
    ) {
        self.technology = technology
        self.cgID = cgID
        self.vendor = vendor
        self.model = model
        self.serial = serial
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isOnline = isOnline
        self.isActive = isActive
        self.isMain = isMain
        self.mirrorsCGID = mirrorsCGID
        self.bounds = bounds
        self.route = route
    }
}

/// A connected sink bound to a stable identity.
public struct DisplaySnapshot: Hashable, Sendable {
    public var cgID: UInt32
    public var fingerprint: DisplayFingerprint
    public var name: String
    public var kind: DisplayKind
    public var isBuiltIn: Bool
    public var isOnline: Bool
    public var isActive: Bool
    public var isMain: Bool
    public var mirrorsCGID: UInt32?
    public var bounds: DisplayRect
    public var route: String?
    /// Identical monitors that cannot be told apart. Covers still work, because they address the live display
    /// ID. Hardware is neither changed nor restored, because a saved value could land on the wrong monitor.
    public var isAmbiguous: Bool
    /// An identical monitor is connected, or has been seen next to this one before.
    public var hasTwin: Bool

    public var id: String { fingerprint.publicID }

    public init(
        cgID: UInt32, fingerprint: DisplayFingerprint, name: String, kind: DisplayKind,
        isBuiltIn: Bool, isOnline: Bool = true, isActive: Bool = true, isMain: Bool = false,
        mirrorsCGID: UInt32? = nil, bounds: DisplayRect = DisplayRect(x: 0, y: 0, width: 0, height: 0),
        route: String? = nil, isAmbiguous: Bool = false, hasTwin: Bool = false
    ) {
        self.hasTwin = hasTwin
        self.cgID = cgID
        self.fingerprint = fingerprint
        self.name = name
        self.kind = kind
        self.isBuiltIn = isBuiltIn
        self.isOnline = isOnline
        self.isActive = isActive
        self.isMain = isMain
        self.mirrorsCGID = mirrorsCGID
        self.bounds = bounds
        self.route = route
        self.isAmbiguous = isAmbiguous
    }
}

public enum DisplayRoute {
    /// The registry node a display hangs off, such as `dispext0`, taken from its `IODisplayLocation` path.
    public static func token(fromLocation location: String) -> String? {
        for component in location.split(separator: "/") {
            let name = component.split(separator: "@").first.map(String.init) ?? ""
            let digits = name.dropFirst("dispext".count)
            if name.hasPrefix("dispext"), !digits.isEmpty, digits.allSatisfy(\.isNumber) { return name }
        }
        return nil
    }
}

/// Remembers which port each external monitor was seen on, so identical monitors keep their identity when one
/// of them leaves. Stored in `display-map.json`.
public struct DisplayMap: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    /// `vendor:model:serial` to route to ordinal.
    public var routes: [String: [String: Int]]
    /// `vendor:model:serial` of every monitor that has been seen next to an identical one.
    public var twins: Set<String>

    public init(routes: [String: [String: Int]] = [:], twins: Set<String> = []) {
        version = Self.currentVersion
        self.routes = routes
        self.twins = twins
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        routes = try container.decode([String: [String: Int]].self, forKey: .routes)
        twins = try container.decodeIfPresent(Set<String>.self, forKey: .twins) ?? []
    }
}

public struct DisplayMapStore: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    /// A missing, unreadable or newer file yields an empty map: identities are then derived from what is
    /// connected now, and anything that cannot be told apart is marked ambiguous.
    public func load() -> DisplayMap {
        guard let data = (try? OwnerOnlyFile.read(file)) ?? nil, data.count <= 1 << 20,
              let map = try? JSONDecoder().decode(DisplayMap.self, from: data),
              map.version == DisplayMap.currentVersion else { return DisplayMap() }
        return map
    }

    public func save(_ map: DisplayMap) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try OwnerOnlyFile.write(try encoder.encode(map), to: file)
    }
}

public enum DisplayClassifier {
    private static let virtualMarkers = ["virtual", "sidecar", "airplay", "dummy"]

    /// `override` is the owner's explicit classification and always wins for external displays.
    public static func classify(name: String, isBuiltIn: Bool, vendor: UInt32, technology: PanelTechnology? = nil,
                                override: DisplayKind? = nil) -> DisplayKind {
        if isBuiltIn { return .builtIn }
        if let override, override != .builtIn { return override }
        let lowered = name.lowercased()
        if virtualMarkers.contains(where: lowered.contains) { return .virtual }
        switch technology {
        case .oled: return .oled
        case .lcd: return .lcd
        case nil: break
        }
        if lowered.contains("oled") { return .oled }
        if vendor != 0, !name.isEmpty { return .lcd }
        return .unknown
    }
}

public enum DisplayIdentityResolver {
    public static func resolve(_ raw: [RawDisplay], overrides: [String: DisplayKind] = [:]) -> [DisplaySnapshot] {
        var map = DisplayMap()
        return resolve(raw, overrides: overrides, map: &map)
    }

    /// Binds raw displays to fingerprints.
    ///
    /// Identical monitors report the same vendor, model and serial, so they are told apart by the port each one
    /// hangs off, and `map` remembers the ordinal each port was given. CoreGraphics display IDs are not used for
    /// this: they are renumbered when a monitor leaves, which would hand its identity to the one that stayed.
    public static func resolve(_ raw: [RawDisplay], overrides: [String: DisplayKind] = [:], map: inout DisplayMap) -> [DisplaySnapshot] {
        var ordinals: [UInt32: Int] = [:]
        var ambiguous: Set<UInt32> = []
        var twinned: Set<UInt32> = []
        let externals = Dictionary(grouping: raw.filter { !$0.isBuiltIn }) { "\($0.vendor):\($0.model):\($0.serial)" }

        for (base, group) in externals {
            var known = map.routes[base] ?? [:]
            let routeCounts = Dictionary(group.compactMap(\.route).map { ($0, 1) }, uniquingKeysWith: +)
            let routed = group.filter { display in display.route.map { routeCounts[$0] == 1 } ?? false }
            let unrouted = group.filter { display in !routed.contains(display) }

            if group.count >= 2 { map.twins.insert(base) }
            let hasTwin = map.twins.contains(base) || known.count >= 2
            if hasTwin { twinned.formUnion(group.map(\.cgID)) }

            if group.count == 1, !hasTwin, known.count <= 1, let only = group.first {
                // One monitor of its kind, now and as far as the map knows. It keeps its ordinal on any port.
                let ordinal = known.values.first ?? 0
                ordinals[only.cgID] = ordinal
                if let route = only.route { map.routes[base] = [route: ordinal] }
                continue
            }
            for display in routed.sorted(by: { ($0.route ?? "") < ($1.route ?? "") }) {
                guard let route = display.route else { continue }
                if let ordinal = known[route] {
                    ordinals[display.cgID] = ordinal
                } else {
                    // The lowest ordinals are left to the twins without a port. One of them may have been
                    // the only monitor of its kind until now, and values recorded for it then must not pass
                    // to the monitor on this port.
                    let next = max(known.values.max() ?? -1, unrouted.count - 1) + 1
                    known[route] = next
                    ordinals[display.cgID] = next
                }
            }
            if !routed.isEmpty { map.routes[base] = known }
            // Without a port there is no evidence which twin is which.
            var taken = Set(known.values)
            for display in unrouted.sorted(by: { $0.cgID < $1.cgID }) {
                var candidate = 0
                while taken.contains(candidate) { candidate += 1 }
                taken.insert(candidate)
                ordinals[display.cgID] = candidate
                ambiguous.insert(display.cgID)
            }
        }

        return raw.sorted { $0.cgID < $1.cgID }.map { display in
            let fingerprint = DisplayFingerprint(
                vendor: display.vendor, model: display.model, serial: display.serial,
                builtIn: display.isBuiltIn, ordinal: ordinals[display.cgID] ?? 0
            )
            let kind = DisplayClassifier.classify(
                name: display.name, isBuiltIn: display.isBuiltIn, vendor: display.vendor,
                technology: display.technology, override: overrides[fingerprint.publicID]
            )
            return DisplaySnapshot(
                cgID: display.cgID, fingerprint: fingerprint, name: display.name, kind: kind,
                isBuiltIn: display.isBuiltIn, isOnline: display.isOnline, isActive: display.isActive,
                isMain: display.isMain, mirrorsCGID: display.mirrorsCGID, bounds: display.bounds,
                route: display.route, isAmbiguous: ambiguous.contains(display.cgID),
                hasTwin: twinned.contains(display.cgID)
            )
        }
    }
}

/// The result of asking the system which displays are connected. A failed query is not an empty desk: covers
/// and recovery debt are kept as they are until the system answers again.
public enum InventoryReading: Equatable, Sendable {
    case displays([DisplaySnapshot])
    case failed(code: Int32)

    public var snapshots: [DisplaySnapshot]? {
        if case .displays(let displays) = self { return displays }
        return nil
    }

    /// What to work with next: the fresh list, or `previous` unchanged when the query failed.
    public func resolved(keeping previous: [DisplaySnapshot]) -> [DisplaySnapshot] {
        snapshots ?? previous
    }
}

/// One drawable surface. Hardware mirrors share a surface but remain separate physical sinks.
public struct DrawableSurface: Hashable, Sendable {
    public var primaryCGID: UInt32
    public var memberCGIDs: [UInt32]
    public var groupID: String?

    public init(primaryCGID: UInt32, memberCGIDs: [UInt32], groupID: String?) {
        self.primaryCGID = primaryCGID
        self.memberCGIDs = memberCGIDs
        self.groupID = groupID
    }
}

public enum MirrorResolver {
    private static func root(of display: DisplaySnapshot, in byID: [UInt32: DisplaySnapshot]) -> UInt32 {
        var current = display
        var hops = 0
        while let next = current.mirrorsCGID, let target = byID[next], hops < byID.count {
            current = target
            hops += 1
        }
        return current.cgID
    }

    /// Groups displays by mirror root. A surface with one member is not a mirror group and has no group ID.
    public static func surfaces(_ displays: [DisplaySnapshot]) -> [DrawableSurface] {
        let byID = Dictionary(displays.map { ($0.cgID, $0) }, uniquingKeysWith: { first, _ in first })
        var members: [UInt32: [UInt32]] = [:]
        for display in displays {
            members[root(of: display, in: byID), default: []].append(display.cgID)
        }
        return members.keys.sorted().map { primary in
            let ids = members[primary, default: []].sorted()
            return DrawableSurface(
                primaryCGID: primary, memberCGIDs: ids,
                groupID: ids.count > 1 ? byID[primary]?.id : nil
            )
        }
    }

    /// The mirror group of each display ID, or nil for displays that are not mirrored.
    public static func groupByDisplayID(_ displays: [DisplaySnapshot]) -> [String: String] {
        let byCG = Dictionary(displays.map { ($0.cgID, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: String] = [:]
        for surface in surfaces(displays) {
            guard let group = surface.groupID else { continue }
            for member in surface.memberCGIDs {
                if let display = byCG[member] { result[display.id] = group }
            }
        }
        return result
    }
}
