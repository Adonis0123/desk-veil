import Foundation

/// What the owner asks for.
public enum BlackoutMode: String, Codable, Sendable, CaseIterable {
    case auto
    case brightness
    case overlay
    case gamma
    case ddcStandby = "ddc-standby"
}

/// What a display actually runs.
public enum AppliedMode: String, Codable, Sendable {
    case none
    case brightness
    case overlay
    case gamma
    case ddcStandby = "ddc-standby"
}

/// The honest optical result. `contentOnly` means the pixels show black but a backlight may still glow.
public enum Optics: String, Codable, Sendable {
    case black
    case standby
    case contentOnly = "content-only"
    case lit
    case unknown
}

public enum VeilScope: Equatable, Sendable {
    case all
    case builtin
    case external
    case id(String)

    public var label: String {
        switch self {
        case .all: "all"
        case .builtin: "builtin"
        case .external: "external"
        case .id(let id): id
        }
    }

    public init?(argument: String) {
        switch argument {
        case "all": self = .all
        case "builtin": self = .builtin
        case "external": self = .external
        default:
            guard Self.isDisplayID(argument) else { return nil }
            self = .id(argument)
        }
    }

    public static func isDisplayID(_ text: String) -> Bool {
        guard text.hasPrefix("d-"), text.count == 18 else { return false }
        return HexText.isLowercaseHex(text.dropFirst(2))
    }
}

public struct DisplayCapabilities: Equatable, Sendable {
    public var brightness: Bool
    public var gamma: Bool
    public var ddc: Bool

    public init(brightness: Bool = false, gamma: Bool = false, ddc: Bool = false) {
        self.brightness = brightness
        self.gamma = gamma
        self.ddc = ddc
    }
}

public struct ArmRequest: Equatable, Sendable {
    public var scope: VeilScope
    public var mode: BlackoutMode
    public var modeFor: [String: BlackoutMode]
    public var requireAuth: Bool?

    public init(scope: VeilScope = .all, mode: BlackoutMode = .auto, modeFor: [String: BlackoutMode] = [:], requireAuth: Bool? = nil) {
        self.scope = scope
        self.mode = mode
        self.modeFor = modeFor
        self.requireAuth = requireAuth
    }
}

public struct DisplayPlan: Equatable, Sendable {
    public var displayID: String
    public var target: Bool
    public var mode: AppliedMode
    /// The non-opaque black cover. Every targeted display gets one, whatever else runs.
    public var cover: Bool
    public var zeroBrightness: Bool
    public var zeroGamma: Bool
    public var ddcStandby: Bool
    public var optics: Optics
    /// Set when a requested mode was unavailable and the automatic choice replaced it.
    public var fallbackReason: String?

    public static func untargeted(_ id: String) -> DisplayPlan {
        DisplayPlan(displayID: id, target: false, mode: .none, cover: false, zeroBrightness: false,
                    zeroGamma: false, ddcStandby: false, optics: .lit, fallbackReason: nil)
    }

    /// True when the plan changes a backlight, a transfer table or a monitor's power state.
    public var touchesHardware: Bool {
        zeroBrightness || zeroGamma || ddcStandby
    }
}

public enum StrategyError: Error, Equatable, Sendable {
    case emptyInventory
    case unknownDisplay(String)
    case splitMirrorGroup(String)
    case unsupported(displayID: String, mode: BlackoutMode)
    case noTargets
}

public enum StrategyResolver {
    public static func targets(_ scope: VeilScope, displays: [DisplaySnapshot]) throws -> Set<String> {
        let known = Set(displays.map(\.id))
        let selected: Set<String>
        switch scope {
        case .all: selected = known
        case .builtin: selected = Set(displays.filter(\.isBuiltIn).map(\.id))
        case .external: selected = Set(displays.filter { !$0.isBuiltIn }.map(\.id))
        case .id(let id):
            guard known.contains(id) else { throw StrategyError.unknownDisplay(id) }
            selected = [id]
        }
        // A mirror group shows one picture on several sinks, so covering part of it protects nothing.
        let groups = MirrorResolver.groupByDisplayID(displays)
        for (member, group) in groups where selected.contains(member) {
            let wholeGroup = groups.filter { $0.value == group }.map(\.key)
            if !wholeGroup.allSatisfy(selected.contains) { throw StrategyError.splitMirrorGroup(group) }
        }
        return selected
    }

    public static func resolve(
        _ request: ArmRequest,
        displays: [DisplaySnapshot],
        capabilities: [String: DisplayCapabilities]
    ) throws -> [DisplayPlan] {
        guard !displays.isEmpty else { throw StrategyError.emptyInventory }
        for id in request.modeFor.keys where !displays.contains(where: { $0.id == id }) {
            throw StrategyError.unknownDisplay(id)
        }
        let selected = try targets(request.scope, displays: displays)
        guard !selected.isEmpty else { throw StrategyError.noTargets }

        return try displays.map { display in
            guard selected.contains(display.id) else { return .untargeted(display.id) }
            let caps = capabilities[display.id] ?? DisplayCapabilities()
            // An explicit per-display `auto` is a choice too: it shields the display from the global mode.
            if let explicit = request.modeFor[display.id] {
                guard let plan = plan(explicit, for: display, caps: caps) else {
                    throw StrategyError.unsupported(displayID: display.id, mode: explicit)
                }
                return plan
            }
            if request.mode != .auto {
                if let plan = plan(request.mode, for: display, caps: caps) { return plan }
                var fallback = automatic(for: display, caps: caps)
                fallback.fallbackReason = "mode_unsupported"
                return fallback
            }
            return automatic(for: display, caps: caps)
        }
    }

    /// Targets for a dry probe. Unlike `targets`, an empty desk or an empty selection is an error: a probe that
    /// looked at nothing must not report success.
    public static func probeTargets(_ scope: VeilScope, displays: [DisplaySnapshot]) throws -> Set<String> {
        guard !displays.isEmpty else { throw StrategyError.emptyInventory }
        let selected = try targets(scope, displays: displays)
        guard !selected.isEmpty else { throw StrategyError.noTargets }
        return selected
    }

    /// Which connected displays the scope covers right now. Never fails: a selected display that left selects
    /// nothing, and a mirror group is always taken whole because its sinks show one picture.
    public static func membership(_ scope: VeilScope, displays: [DisplaySnapshot]) -> Set<String> {
        var selected: Set<String>
        switch scope {
        case .all: selected = Set(displays.map(\.id))
        case .builtin: selected = Set(displays.filter(\.isBuiltIn).map(\.id))
        case .external: selected = Set(displays.filter { !$0.isBuiltIn }.map(\.id))
        case .id(let id): selected = displays.contains { $0.id == id } ? [id] : []
        }
        let groups = MirrorResolver.groupByDisplayID(displays)
        let touched = Set(selected.compactMap { groups[$0] })
        for (member, group) in groups where touched.contains(group) { selected.insert(member) }
        return selected
    }

    /// Plans after a display change while veiled. The scope is applied again to what is connected now, so a
    /// display outside the request is never veiled and one inside it is veiled as soon as it appears. A display
    /// that was already veiled keeps its plan, including any fallback it took. Only an OLED under the cover alone
    /// may still get its zero table.
    ///
    /// `quarantined` holds displays whose standby was rolled back in this session. They get no standby,
    /// however often they leave and return: the plan of a display that left is forgotten, the quarantine is not.
    public static func reconcile(
        _ request: ArmRequest,
        displays: [DisplaySnapshot],
        capabilities: [String: DisplayCapabilities],
        previous: [DisplayPlan],
        quarantined: Set<String> = []
    ) -> [DisplayPlan] {
        let selected = membership(request.scope, displays: displays)
        let before = Dictionary(previous.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
        return displays.map { display in
            guard selected.contains(display.id) else { return .untargeted(display.id) }
            let kept = before[display.id].flatMap { $0.target ? $0 : nil }
            let wanted = request.modeFor[display.id] ?? request.mode
            if quarantined.contains(display.id), kept?.ddcStandby ?? (wanted == .ddcStandby) {
                var cover = wanted == .auto
                    ? automatic(for: display, caps: capabilities[display.id] ?? DisplayCapabilities())
                    : base(display, mode: .overlay, optics: blackContentOptics(display.kind))
                cover.fallbackReason = "standby_quarantined"
                return cover
            }
            let caps = capabilities[display.id] ?? DisplayCapabilities()
            if let kept {
                // An OLED that came back before its port was known got the cover alone. It gets the zero table as
                // soon as the port shows.
                guard wanted == .auto, display.kind == .oled, kept.mode == .overlay else { return kept }
                let better = automatic(for: display, caps: caps)
                return better.zeroGamma ? better : kept
            }
            if let plan = plan(wanted, for: display, caps: caps) { return plan }
            var fallback = automatic(for: display, caps: caps)
            fallback.fallbackReason = "mode_unsupported"
            return fallback
        }
    }

    /// The same plans with every hardware backend removed: covers only. Used when nothing supervises the
    /// session, so there is nobody to put hardware back after a crash.
    public static func coverOnly(_ plans: [DisplayPlan], displays: [DisplaySnapshot], reason: String) -> [DisplayPlan] {
        plans.map { plan in
            guard plan.target, plan.touchesHardware else { return plan }
            let kind = displays.first { $0.id == plan.displayID }?.kind ?? .unknown
            return DisplayPlan(displayID: plan.displayID, target: true, mode: .overlay, cover: true, zeroBrightness: false,
                               zeroGamma: false, ddcStandby: false, optics: coverOptics(kind), fallbackReason: reason)
        }
    }

    /// What a display shows when only the black cover is in effect.
    public static func coverOptics(_ kind: DisplayKind) -> Optics {
        blackContentOptics(kind)
    }

    private static func base(_ display: DisplaySnapshot, mode: AppliedMode, optics: Optics) -> DisplayPlan {
        DisplayPlan(displayID: display.id, target: true, mode: mode, cover: true, zeroBrightness: false,
                    zeroGamma: false, ddcStandby: false, optics: optics, fallbackReason: nil)
    }

    /// The optical result of showing pure black content with the panel still powered.
    private static func blackContentOptics(_ kind: DisplayKind) -> Optics {
        switch kind {
        case .oled: .black
        case .builtIn, .lcd, .virtual: .contentOnly
        case .unknown: .unknown
        }
    }

    public static func automatic(for display: DisplaySnapshot, caps: DisplayCapabilities) -> DisplayPlan {
        if display.kind == .builtIn, caps.brightness {
            var plan = base(display, mode: .brightness, optics: .black)
            plan.zeroBrightness = true
            return plan
        }
        // The cover alone leaves the pointer and the privacy dot lit (F-28). Black content is all an OLED has to
        // hide them, and a zero table turns both black (F-31). Without a port a twin could later be given this
        // monitor's table, so such a display keeps the cover.
        if display.kind == .oled, caps.gamma, display.route != nil, !display.isAmbiguous {
            var plan = base(display, mode: .gamma, optics: .black)
            plan.zeroGamma = true
            return plan
        }
        return base(display, mode: .overlay, optics: blackContentOptics(display.kind))
    }

    /// Nil when the display cannot run `mode`.
    public static func plan(_ mode: BlackoutMode, for display: DisplaySnapshot, caps: DisplayCapabilities) -> DisplayPlan? {
        switch mode {
        case .auto:
            return automatic(for: display, caps: caps)
        case .overlay:
            return base(display, mode: .overlay, optics: blackContentOptics(display.kind))
        case .brightness:
            guard caps.brightness else { return nil }
            var plan = base(display, mode: .brightness, optics: .black)
            plan.zeroBrightness = true
            return plan
        case .gamma:
            guard caps.gamma else { return nil }
            var plan = base(display, mode: .gamma, optics: blackContentOptics(display.kind))
            plan.zeroGamma = true
            return plan
        case .ddcStandby:
            guard caps.ddc, !display.isBuiltIn, display.kind != .virtual else { return nil }
            var plan = base(display, mode: .ddcStandby, optics: .standby)
            plan.ddcStandby = true
            return plan
        }
    }
}

/// Which displays are really covered, judged by the cover windows that exist.
public enum CoverageRule {
    /// The drawable surfaces that need a cover: one per mirror group with a targeted member, on its primary.
    public static func expectedCovers(displays: [DisplaySnapshot], plans: [DisplayPlan]) -> Set<UInt32> {
        let targeted = Set(plans.filter { $0.target && $0.cover }.map(\.displayID))
        var result: Set<UInt32> = []
        for surface in MirrorResolver.surfaces(displays) {
            let members = displays.filter { surface.memberCGIDs.contains($0.cgID) }
            if members.contains(where: { targeted.contains($0.id) }) { result.insert(surface.primaryCGID) }
        }
        return result
    }

    /// IDs of targeted displays whose surface carries an installed cover. `installed` is what the window
    /// system holds, not what was requested.
    public static func protected(displays: [DisplaySnapshot], plans: [DisplayPlan], installed: Set<UInt32>) -> Set<String> {
        let targeted = Set(plans.filter { $0.target && $0.cover }.map(\.displayID))
        var result: Set<String> = []
        for surface in MirrorResolver.surfaces(displays) where installed.contains(surface.primaryCGID) {
            for display in displays where surface.memberCGIDs.contains(display.cgID) && targeted.contains(display.id) {
                result.insert(display.id)
            }
        }
        return result
    }
}

/// Where the owner authenticates: one drawable surface that is lit for the prompt while the rest stay black.
public struct AuthSurface: Equatable, Sendable {
    /// The display the prompt host covers. For a mirror group this is the group's primary.
    public var hostCGID: UInt32
    /// Every physical sink that shows this surface. Each one gets its backlight, table and power back.
    public var members: [DisplaySnapshot]

    /// The built-in display's surface when there is one, else the main display's, else the first. Only a
    /// surface whose mirror root is online and active is considered: a display that is merely connected draws
    /// nothing, so a prompt sent there could never be answered.
    public static func select(_ displays: [DisplaySnapshot]) -> AuthSurface? {
        let surfaces = MirrorResolver.surfaces(displays).filter { surface in
            displays.contains { $0.cgID == surface.primaryCGID && $0.isOnline && $0.isActive }
        }
        func members(_ surface: DrawableSurface) -> [DisplaySnapshot] {
            displays.filter { surface.memberCGIDs.contains($0.cgID) }
        }
        let chosen = surfaces.first { members($0).contains(where: \.isBuiltIn) }
            ?? surfaces.first { members($0).contains(where: \.isMain) }
            ?? surfaces.first
        return chosen.map { AuthSurface(hostCGID: $0.primaryCGID, members: members($0)) }
    }
}

/// Whether the surface the owner is about to authenticate on is readable. The prompt starts only on `ready`.
public struct AuthPreparation: Equatable, Sendable {
    public enum Verdict: Equatable, Sendable {
        /// A monitor has not confirmed its power-on yet.
        case waiting
        case ready
        /// A token such as `brightness_restore_failed`. The session goes back to black.
        case failed(String)
    }

    private var wakes: Set<String> = []
    private var failure: String?

    public init() {}

    /// The result of putting a backlight or a transfer table back on one physical sink.
    public mutating func record(_ step: String, succeeded: Bool) {
        if !succeeded, failure == nil { failure = "\(step)_restore_failed" }
    }

    public mutating func awaitWake(_ id: String) {
        wakes.insert(id)
    }

    public mutating func wakeFinished(_ id: String, succeeded: Bool) {
        guard wakes.remove(id) != nil else { return }
        if !succeeded, failure == nil { failure = "ddc_wake_failed" }
    }

    /// Called when a monitor took too long to confirm.
    public mutating func timedOut() {
        if !wakes.isEmpty, failure == nil { failure = "ddc_wake_timeout" }
    }

    public var verdict: Verdict {
        if let failure { return .failed(failure) }
        return wakes.isEmpty ? .ready : .waiting
    }
}

/// Which rectangle of the authentication host is left clear for the system prompt.
public enum PromptCutout {
    public static let minimumSide = 80.0

    /// `candidates` are the frames of on-screen windows owned by the system's authentication UI. A rectangle
    /// is cleared only when exactly one qualifies and it lies wholly on `display`. Two candidates are never
    /// merged: their bounding box would also clear whatever lies between them.
    public static func select(candidates: [DisplayRect], display: DisplayRect) -> DisplayRect? {
        let sized = candidates.filter { $0.width >= minimumSide && $0.height >= minimumSide }
        guard sized.count == 1, let only = sized.first else { return nil }
        let inside = only.x >= display.x && only.y >= display.y
            && only.x + only.width <= display.x + display.width
            && only.y + only.height <= display.y + display.height
        return inside ? only : nil
    }
}

/// Whether a watchdog stands behind the session. Hardware is darkened only while one does.
public struct Supervision: Equatable, Sendable {
    public static let retryInterval: TimeInterval = 10
    public static let maximumRetries = 3

    public private(set) var isEstablished = false
    /// Set when a watchdog that was running went away during the session.
    public private(set) var wasLost = false
    private var nextRetry: TimeInterval = 0
    private var retries = 0

    public init() {}

    public var permitsHardware: Bool { isEstablished }

    public mutating func established() {
        isEstablished = true
        wasLost = false
        retries = 0
    }

    /// True when this call is the one that noticed the loss.
    public mutating func lost(at now: TimeInterval) -> Bool {
        guard isEstablished else { return false }
        isEstablished = false
        wasLost = true
        nextRetry = now + Self.retryInterval
        return true
    }

    /// True when a new watchdog may be started now. Bounded, so a helper that keeps dying is not restarted
    /// for ever.
    public mutating func shouldRetry(at now: TimeInterval) -> Bool {
        guard wasLost, !isEstablished, retries < Self.maximumRetries, now >= nextRetry else { return false }
        retries += 1
        nextRetry = now + Self.retryInterval
        return true
    }

    public mutating func ended() {
        self = Supervision()
    }
}
