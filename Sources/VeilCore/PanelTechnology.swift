import Foundation

/// The panel type a monitor declares about itself.
public enum PanelTechnology: Hashable, Sendable {
    case lcd
    case oled
}

/// The fields of a monitor's raw EDID that DeskVeil needs (F-24).
public struct EDIDSummary: Equatable, Sendable {
    /// Matches what CoreGraphics reports for the same monitor.
    public struct Identity: Hashable, Sendable {
        public var vendor: UInt32
        public var model: UInt32
        public var serial: UInt32

        public init(vendor: UInt32, model: UInt32, serial: UInt32) {
            self.vendor = vendor
            self.model = model
            self.serial = serial
        }
    }

    public var identity: Identity
    public var technology: PanelTechnology?

    private static let blockSize = 128
    private static let displayIDExtension: UInt8 = 0x70
    private static let displayParameters: UInt8 = 0x21
    private static let technologyOffset = 27

    /// Nil when the bytes are not an EDID. The monitor supplies them, so every length is checked.
    public init?(_ bytes: [UInt8]) {
        guard bytes.count >= Self.blockSize, Array(bytes[0..<8]) == [0, 255, 255, 255, 255, 255, 255, 0],
              bytes[0..<Self.blockSize].reduce(0, &+) == 0 else { return nil }
        identity = Identity(
            vendor: UInt32(bytes[8]) << 8 | UInt32(bytes[9]),
            model: UInt32(bytes[11]) << 8 | UInt32(bytes[10]),
            serial: UInt32(bytes[15]) << 24 | UInt32(bytes[14]) << 16 | UInt32(bytes[13]) << 8 | UInt32(bytes[12])
        )
        // Byte 126 counts the extensions, but HDMI monitors with many of them may declare fewer than they send.
        // Every DisplayID extension carries its own checksum, so the blocks that arrived are walked instead.
        guard bytes[126] > 0 else { return }
        technology = stride(from: Self.blockSize, through: bytes.count - Self.blockSize, by: Self.blockSize)
            .lazy.compactMap { Self.technology(inExtension: Array(bytes[$0..<$0 + Self.blockSize])) }.first
    }

    /// Reads the Display Device Technology field of a DisplayID 2.x section. DisplayID 1.x has no such block.
    private static func technology(inExtension block: [UInt8]) -> PanelTechnology? {
        guard block[0] == displayIDExtension, block.reduce(0, &+) == 0, block[1] >> 4 == 2 else { return nil }
        let end = 5 + Int(block[2])
        guard end < blockSize else { return nil }
        var start = 5
        while start + 3 <= end {
            let payload = start + 3
            let length = Int(block[start + 2])
            guard payload + length <= end else { return nil }
            if block[start] == displayParameters, length > technologyOffset {
                switch block[payload + technologyOffset] >> 4 & 0b111 {
                case 1: return .lcd
                case 2: return .oled
                default: return nil
                }
            }
            start = payload + length
        }
        return nil
    }
}
