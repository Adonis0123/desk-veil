import VeilCore

enum Fixture {
    static let rawBuiltIn = RawDisplay(
        cgID: 1, vendor: 1552, model: 41057, serial: 0, name: "Color LCD", isBuiltIn: true, isMain: true,
        bounds: DisplayRect(x: 0, y: 0, width: 1512, height: 982)
    )
    static let rawOLED = RawDisplay(
        cgID: 4, vendor: 13929, model: 19671, serial: 7, name: "MPG272UX OLED", isBuiltIn: false,
        bounds: DisplayRect(x: -221, y: -1080, width: 1920, height: 1080)
    )
    static let rawLCD = RawDisplay(
        cgID: 5, vendor: 4268, model: 100, serial: 9, name: "P275H2V", isBuiltIn: false,
        bounds: DisplayRect(x: 1512, y: 0, width: 2560, height: 1440)
    )
    static let rawUnknown = RawDisplay(cgID: 6, vendor: 0, model: 0, serial: 0, name: "", isBuiltIn: false)

    static var four: [DisplaySnapshot] {
        DisplayIdentityResolver.resolve([rawBuiltIn, rawOLED, rawLCD, rawUnknown])
    }
    static var builtIn: DisplaySnapshot { four[0] }
    static var oled: DisplaySnapshot { four[1] }
    static var lcd: DisplaySnapshot { four[2] }
    static var unknown: DisplaySnapshot { four[3] }

    static var fullCapabilities: [String: DisplayCapabilities] {
        [
            builtIn.id: DisplayCapabilities(brightness: true, gamma: true, ddc: false),
            oled.id: DisplayCapabilities(brightness: false, gamma: true, ddc: true),
            lcd.id: DisplayCapabilities(brightness: false, gamma: true, ddc: true),
            unknown.id: DisplayCapabilities(),
        ]
    }
}
