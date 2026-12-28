import CoreGraphics
import Foundation
import IOKit
import VeilCore

/// DDC/CI to one external monitor over the Apple Silicon `IOAVService` I2C path.
///
/// Framing and addressing follow waydabber/m1ddc (MIT). The packet bytes come from `VeilCore.DDCFraming`, which
/// also refuses VCP 0xD6 = 5.
///
/// An endpoint is used from one queue at a time: `DDCCommander` gives every monitor its own serial queue.
public final class DDCEndpoint: @unchecked Sendable {
    private let service: AnyObject
    private let chipAddress: UInt32

    private init(service: AnyObject, chipAddress: UInt32) {
        self.service = service
        self.chipAddress = chipAddress
    }

    private struct Proxy {
        var path: String
        var providerClass: String
        var service: io_service_t
    }

    private static func externalProxies() -> [Proxy] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }
        var result: [Proxy] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            // The "Embedded" proxy is the built-in panel and is never addressed.
            guard location == "External" else {
                IOObjectRelease(entry)
                continue
            }
            var providerClass = ""
            var parent: io_registry_entry_t = 0
            if IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS {
                providerClass = IORegistryEntryCreateCFProperty(parent, "EPICProviderClass" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String ?? ""
                IOObjectRelease(parent)
            }
            let path = IORegistryEntryCopyPath(entry, kIOServicePlane)?.takeRetainedValue() as String? ?? ""
            result.append(Proxy(path: path, providerClass: providerClass, service: entry))
        }
        return result
    }

    /// The proxy sits under a node named like `dispext0:dcpav-service-epic:0`.
    static func path(_ path: String, containsNode token: String) -> Bool {
        path.split(separator: "/").contains { component in
            component.split(whereSeparator: { $0 == "@" || $0 == ":" }).first.map(String.init) == token
        }
    }

    private static func make(_ match: Proxy) -> DDCEndpoint? {
        guard let create = PrivateSymbols.shared.avServiceCreate, let raw = create(kCFAllocatorDefault, match.service) else {
            return nil
        }
        let service = Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
        // Displays behind an MCDP29xx DisplayPort-to-HDMI converter answer on a different chip address.
        return DDCEndpoint(service: service, chipAddress: match.providerClass == "AppleDCPMCDP29XX" ? 0xB7 : 0x37)
    }

    /// Nil when the display has no DDC route that can be attributed to it with certainty.
    public static func find(for id: CGDirectDisplayID) -> DDCEndpoint? {
        guard PrivateSymbols.shared.hasDDC, CGDisplayIsBuiltin(id) == 0 else { return nil }
        let proxies = externalProxies()
        defer { proxies.forEach { IOObjectRelease($0.service) } }

        let token = DisplayInventory.route(of: id)
        var match = token.flatMap { token in proxies.first { path($0.path, containsNode: token) } }
        if match == nil, token == nil, case .success(let online) = DisplayInventory.onlineIDs() {
            // With exactly one external display and one external proxy the pairing is unambiguous.
            let externals = online.filter { CGDisplayIsBuiltin($0) == 0 }
            if externals == [id], proxies.count == 1 { match = proxies[0] }
        }
        return match.flatMap(make)
    }

    /// The endpoint on a port, for a monitor that is not on the display list right now. Standby can take a
    /// monitor off the list, and this is the only way left to wake it.
    public static func find(route: String) -> DDCEndpoint? {
        guard PrivateSymbols.shared.hasDDC else { return nil }
        let proxies = externalProxies()
        defer { proxies.forEach { IOObjectRelease($0.service) } }
        return proxies.first { path($0.path, containsNode: route) }.flatMap(make)
    }

    private var servicePointer: UnsafeRawPointer {
        UnsafeRawPointer(Unmanaged.passUnretained(service).toOpaque())
    }

    /// Blocks for roughly 70 ms per attempt. Call it off the main thread.
    public func read(_ code: UInt8, attempts: Int = 3) -> DDCReply? {
        guard let write = PrivateSymbols.shared.avServiceWrite, let read = PrivateSymbols.shared.avServiceRead else {
            return nil
        }
        for _ in 0..<attempts {
            var request = DDCFraming.readRequest(code: code)
            usleep(10_000)
            guard write(servicePointer, chipAddress, DDCFraming.dataAddress, &request, UInt32(request.count)) == 0 else {
                usleep(50_000)
                continue
            }
            var reply = [UInt8](repeating: 0, count: DDCFraming.replyLength)
            usleep(50_000)
            if read(servicePointer, chipAddress, DDCFraming.dataAddress, &reply, UInt32(reply.count)) == 0,
               let parsed = DDCFraming.parseReadReply(reply, code: code) {
                return parsed
            }
            usleep(50_000)
        }
        return nil
    }

    /// Throws for any write the policy forbids, before a byte reaches the bus.
    @discardableResult
    public func write(_ code: UInt8, _ value: UInt16) throws -> Bool {
        var request = try DDCFraming.writeRequest(code: code, value: value)
        guard let write = PrivateSymbols.shared.avServiceWrite else { return false }
        var succeeded = false
        // Monitors drop single writes often enough that m1ddc sends each one twice.
        for _ in 0..<2 {
            usleep(10_000)
            if write(servicePointer, chipAddress, DDCFraming.dataAddress, &request, UInt32(request.count)) == 0 {
                succeeded = true
            }
        }
        return succeeded
    }

    public func standby() -> Bool {
        (try? write(DDCPolicy.powerMode, DDCPolicy.powerStandby)) ?? false
    }

    public func wake() -> Bool {
        (try? write(DDCPolicy.powerMode, DDCPolicy.powerOn)) ?? false
    }

    public func readLuminance() -> UInt16? {
        DDCPolicy.dimmableLuminance(from: read(DDCPolicy.luminance))
    }

    public func setLuminance(_ value: UInt16) -> Bool {
        (try? write(DDCPolicy.luminance, value)) ?? false
    }
}
