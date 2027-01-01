import CoreGraphics
import Foundation
import IOKit

/// Private system entry points, resolved at run time.
///
/// Nothing here is linked at build time. A symbol that disappears in a later macOS turns into a nil member and
/// a failed `doctor` check, while every other backend keeps working.
struct PrivateSymbols: Sendable {
    typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    typealias CanChangeBrightness = @convention(c) (CGDirectDisplayID) -> Bool
    typealias CreateInfoDictionary = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?
    typealias AVServiceCreate = @convention(c) (CFAllocator?, io_service_t) -> UnsafeMutableRawPointer?
    typealias AVServiceI2C = @convention(c) (UnsafeRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
    typealias MainConnectionID = @convention(c) () -> Int32
    typealias CursorIsVisible = @convention(c) () -> Int32
    typealias SetConnectionProperty = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    /// Window spaces. All of them or none: a space that can be created but not raised is of no use.
    struct Spaces: Sendable {
        typealias Create = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
        typealias SetLevel = @convention(c) (Int32, UInt64, Int32) -> Void
        typealias GetLevel = @convention(c) (Int32, UInt64) -> Int32
        typealias Destroy = @convention(c) (Int32, UInt64) -> Void
        typealias Show = @convention(c) (Int32, CFArray) -> Void
        typealias AddWindows = @convention(c) (Int32, CFArray, CFArray) -> Void

        let create: Create
        let setLevel: SetLevel
        let getLevel: GetLevel
        let destroy: Destroy
        let show: Show
        let addWindows: AddWindows
        let lockScreenLevel: Int32
    }

    let getBrightness: GetBrightness?
    let setBrightness: SetBrightness?
    let canChangeBrightness: CanChangeBrightness?
    let createInfoDictionary: CreateInfoDictionary?
    let avServiceCreate: AVServiceCreate?
    let avServiceRead: AVServiceI2C?
    let avServiceWrite: AVServiceI2C?
    let mainConnectionID: MainConnectionID?
    let setConnectionProperty: SetConnectionProperty?
    let cursorIsVisible: CursorIsVisible?
    let spaces: Spaces?
    let hasKeyboardBrightnessClient: Bool

    static let shared = PrivateSymbols()

    private init() {
        let frameworks = "/System/Library/PrivateFrameworks"
        let displayServices = dlopen("\(frameworks)/DisplayServices.framework/DisplayServices", RTLD_LAZY)
        _ = dlopen("\(frameworks)/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        // RTLD_DEFAULT: CoreDisplay and IOKit are already loaded through CoreGraphics.
        let global = UnsafeMutableRawPointer(bitPattern: -2)

        func resolve<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T? {
            guard let handle, let symbol = dlsym(handle, name) else { return nil }
            return unsafeBitCast(symbol, to: type)
        }

        getBrightness = resolve(displayServices, "DisplayServicesGetBrightness", as: GetBrightness.self)
        setBrightness = resolve(displayServices, "DisplayServicesSetBrightness", as: SetBrightness.self)
        canChangeBrightness = resolve(displayServices, "DisplayServicesCanChangeBrightness", as: CanChangeBrightness.self)
        createInfoDictionary = resolve(global, "CoreDisplay_DisplayCreateInfoDictionary", as: CreateInfoDictionary.self)
        avServiceCreate = resolve(global, "IOAVServiceCreateWithService", as: AVServiceCreate.self)
        avServiceRead = resolve(global, "IOAVServiceReadI2C", as: AVServiceI2C.self)
        avServiceWrite = resolve(global, "IOAVServiceWriteI2C", as: AVServiceI2C.self)
        mainConnectionID = resolve(global, "CGSMainConnectionID", as: MainConnectionID.self)
        setConnectionProperty = resolve(global, "CGSSetConnectionProperty", as: SetConnectionProperty.self)
        cursorIsVisible = resolve(global, "CGCursorIsVisible", as: CursorIsVisible.self)
        if let create = resolve(global, "CGSSpaceCreate", as: Spaces.Create.self),
           let setLevel = resolve(global, "CGSSpaceSetAbsoluteLevel", as: Spaces.SetLevel.self),
           let getLevel = resolve(global, "CGSSpaceGetAbsoluteLevel", as: Spaces.GetLevel.self),
           let destroy = resolve(global, "CGSSpaceDestroy", as: Spaces.Destroy.self),
           let show = resolve(global, "CGSShowSpaces", as: Spaces.Show.self),
           let addWindows = resolve(global, "CGSAddWindowsToSpaces", as: Spaces.AddWindows.self),
           let lockScreenLevel = dlsym(global, "kSLSSpaceAbsoluteLevelScreenLock") {
            spaces = Spaces(create: create, setLevel: setLevel, getLevel: getLevel, destroy: destroy, show: show,
                            addWindows: addWindows, lockScreenLevel: lockScreenLevel.load(as: Int32.self))
        } else {
            spaces = nil
        }
        hasKeyboardBrightnessClient = NSClassFromString("KeyboardBrightnessClient") != nil
    }

    var hasBrightness: Bool { getBrightness != nil && setBrightness != nil }
    var hasDDC: Bool { avServiceCreate != nil && avServiceRead != nil && avServiceWrite != nil }
    var hasCoverSpace: Bool { mainConnectionID != nil && spaces != nil }
    var hasBackgroundCursor: Bool { mainConnectionID != nil && setConnectionProperty != nil }
}
