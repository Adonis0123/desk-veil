import Foundation

/// A global shortcut. Modifier bits are DeskVeil's own, so the stored value does not depend on any framework.
public struct Hotkey: Codable, Equatable, Sendable {
    public struct Modifiers: OptionSet, Codable, Equatable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    public var keyCode: UInt16
    public var modifiers: Modifiers
    /// The key's label as shown when it was recorded, such as "L".
    public var keyLabel: String

    public init(keyCode: UInt16, modifiers: Modifiers, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    /// Control-Option-L: free of the system's Lock Screen (Control-Command-Q) and Dock (Option-Command-D).
    public static let standard = Hotkey(keyCode: 37, modifiers: [.control, .option], keyLabel: "L")

    public var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        return text + keyLabel.uppercased()
    }

    /// A shortcut needs Control, Option or Command. Shift alone would fire while typing.
    public var isUsable: Bool {
        !modifiers.intersection([.control, .option, .command]).isEmpty && !keyLabel.isEmpty
    }
}

public enum UILanguage: String, Codable, CaseIterable, Equatable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var hotkey: Hotkey
    public var requireAuth: Bool
    /// The owner's classification per display ID, for panels the name heuristic gets wrong.
    public var kinds: [String: DisplayKind]
    /// Set once the panel has opened by itself after the first launch, so it never does again.
    public var hasShownOnboarding: Bool
    /// Automatically veil after a period without physical keyboard or pointer input.
    public var idleVeil: IdleVeilConfig
    /// Lower external LCD backlight luminance to 0 via DDC/CI VCP 0x10 while veiled and restore on reveal.
    public var dimExternalLCD: Bool
    /// Send DDC-capable external monitors to standby once a veil has lasted `ExternalRest.delay`. Off by default:
    /// long standbys and wakes with several monitors have not been measured.
    public var restExternalDisplays: Bool
    /// Show a remote-visible status badge while veiled (hidden underneath covers on physical screens). A click on
    /// it opens the settings; closing it lasts until the veil ends and does not change this value.
    public var showVeilIndicator: Bool
    /// Where the owner dragged the badge, per display UUID: its left edge as a share of the display width.
    public var badgePositions: [String: Double]
    /// Optional UI language override for the menu bar panel and countdown HUD.
    public var uiLanguage: UILanguage

    public init(
        hotkey: Hotkey = .standard, requireAuth: Bool = false, kinds: [String: DisplayKind] = [:],
        hasShownOnboarding: Bool = false, idleVeil: IdleVeilConfig = IdleVeilConfig(),
        dimExternalLCD: Bool = true, restExternalDisplays: Bool = false, showVeilIndicator: Bool = true, uiLanguage: UILanguage = .system,
        badgePositions: [String: Double] = [:]
    ) {
        self.hotkey = hotkey
        self.requireAuth = requireAuth
        self.kinds = kinds
        self.hasShownOnboarding = hasShownOnboarding
        self.idleVeil = idleVeil
        self.dimExternalLCD = dimExternalLCD
        self.restExternalDisplays = restExternalDisplays
        self.showVeilIndicator = showVeilIndicator
        self.uiLanguage = uiLanguage
        self.badgePositions = badgePositions
    }

    private enum CodingKeys: String, CodingKey {
        case hotkey, requireAuth, kinds, hasShownOnboarding, idleVeil, dimExternalLCD, restExternalDisplays, showVeilIndicator, uiLanguage, badgePositions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hotkey = try container.decodeIfPresent(Hotkey.self, forKey: .hotkey) ?? .standard
        requireAuth = try container.decodeIfPresent(Bool.self, forKey: .requireAuth) ?? false
        kinds = try container.decodeIfPresent([String: DisplayKind].self, forKey: .kinds) ?? [:]
        // Absent in files written before the key existed.
        hasShownOnboarding = try container.decodeIfPresent(Bool.self, forKey: .hasShownOnboarding) ?? false
        idleVeil = try container.decodeIfPresent(IdleVeilConfig.self, forKey: .idleVeil) ?? IdleVeilConfig()
        dimExternalLCD = try container.decodeIfPresent(Bool.self, forKey: .dimExternalLCD) ?? true
        restExternalDisplays = try container.decodeIfPresent(Bool.self, forKey: .restExternalDisplays) ?? false
        showVeilIndicator = try container.decodeIfPresent(Bool.self, forKey: .showVeilIndicator) ?? true
        uiLanguage = try container.decodeIfPresent(UILanguage.self, forKey: .uiLanguage) ?? .system
        badgePositions = try container.decodeIfPresent([String: Double].self, forKey: .badgePositions) ?? [:]
        if !hotkey.isUsable { hotkey = .standard }
    }
}

public struct ConfigStore: Sendable {
    public let file: URL

    public init(file: URL) {
        self.file = file
    }

    /// A missing or unreadable file yields the defaults.
    public func load() -> AppConfig {
        guard let data = (try? OwnerOnlyFile.read(file)) ?? nil,
              let config = try? JSONDecoder().decode(AppConfig.self, from: data) else { return AppConfig() }
        return config
    }

    public func save(_ config: AppConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try OwnerOnlyFile.write(try encoder.encode(config), to: file)
    }
}
