import Foundation
import VeilCore

/// A request from the CLI to the menu bar app. One JSON object per line, one request per connection.
public struct IPCRequest: Codable, Equatable, Sendable {
    public var v: Int
    public var id: String
    public var op: VeilOperation
    public var scope: String?
    public var mode: BlackoutMode?
    public var modeFor: [String: BlackoutMode]?
    public var requireAuth: Bool?
    public var live: Bool?

    public init(op: VeilOperation, scope: String? = nil, mode: BlackoutMode? = nil,
                modeFor: [String: BlackoutMode]? = nil, requireAuth: Bool? = nil, live: Bool? = nil) {
        v = VeilResponse.schemaVersion
        id = UUID().uuidString.lowercased()
        self.op = op
        self.scope = scope
        self.mode = mode
        self.modeFor = modeFor
        self.requireAuth = requireAuth
        self.live = live
    }

    public init(on request: ArmRequest) {
        self.init(op: .on, scope: request.scope.label, mode: request.mode,
                  modeFor: request.modeFor.isEmpty ? nil : request.modeFor, requireAuth: request.requireAuth)
    }

    /// Nil when the request carries a scope the protocol does not define.
    public var armRequest: ArmRequest? {
        guard let parsed = VeilScope(argument: scope ?? "all") else { return nil }
        return ArmRequest(scope: parsed, mode: mode ?? .auto, modeFor: modeFor ?? [:], requireAuth: requireAuth)
    }
}

public enum IPCError: Error, Equatable, Sendable {
    /// Nothing is listening: the menu bar app is not running.
    case notRunning
    case pathTooLong
    case io(String)
    case badReply
    /// Another DeskVeil is answering on the socket. It is left alone.
    case inUse
}

/// Collects one newline-terminated message, refusing anything longer than `limit` bytes.
public struct LineAccumulator: Sendable {
    public enum Step: Equatable, Sendable {
        case needMore
        case line(Data)
        /// The message exceeded the limit. Nothing of it is returned.
        case overflow
    }

    public let limit: Int
    private var buffer = Data()

    public init(limit: Int) {
        self.limit = limit
    }

    /// The length is checked before every append, including the fragment that carries the newline.
    public mutating func feed(_ bytes: some Collection<UInt8>) -> Step {
        let fragment = bytes.prefix { $0 != 0x0A }
        guard buffer.count + fragment.count <= limit else { return .overflow }
        buffer.append(contentsOf: fragment)
        return fragment.count < bytes.count ? .line(buffer) : .needMore
    }
}

enum IPCSocket {
    static let maximumMessageBytes = 256 * 1024

    static func address(for path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { throw IPCError.pathTooLong }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
            buffer[bytes.count] = 0
        }
        return address
    }

    /// False when the socket could not be protected against SIGPIPE, which happens when the peer has already
    /// hung up. Writing to such a socket would kill the process.
    @discardableResult
    static func setTimeout(_ descriptor: Int32, seconds: Int) -> Bool {
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSignal: Int32 = 1
        return setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0
    }

    /// Reads up to the first newline. Nil on timeout, on a closed peer or past the size limit.
    static func readLine(_ descriptor: Int32) -> Data? {
        var accumulator = LineAccumulator(limit: maximumMessageBytes)
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(descriptor, &chunk, chunk.count)
            if count <= 0 { return nil }
            switch accumulator.feed(chunk[0..<count]) {
            case .needMore: continue
            case .line(let data): return data
            case .overflow: return nil
            }
        }
    }

    static func writeLine(_ descriptor: Int32, _ payload: Data) -> Bool {
        var message = payload
        message.append(0x0A)
        return message.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }
}

public enum IPCClient {
    /// `timeout` bounds the whole exchange. Arming with DDC standby can take several seconds.
    public static func send(_ request: IPCRequest, socket: URL, timeout: Int = 20) throws -> VeilResponse {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw IPCError.io("socket: errno \(errno)") }
        defer { close(descriptor) }
        IPCSocket.setTimeout(descriptor, seconds: timeout)
        var address = try IPCSocket.address(for: socket.path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            if errno == ENOENT || errno == ECONNREFUSED { throw IPCError.notRunning }
            throw IPCError.io("connect: errno \(errno)")
        }
        guard IPCSocket.writeLine(descriptor, try JSONEncoder().encode(request)) else {
            throw IPCError.io("write: errno \(errno)")
        }
        guard let line = IPCSocket.readLine(descriptor),
              let response = try? JSONDecoder().decode(VeilResponse.self, from: line) else {
            throw IPCError.badReply
        }
        return response
    }
}

/// Listens on an owner-only Unix socket. No network listener exists anywhere in DeskVeil.
public final class IPCServer: @unchecked Sendable {
    public typealias Reply = @Sendable (VeilResponse) -> Void
    public typealias Handler = @Sendable (IPCRequest, @escaping Reply) -> Void

    private let socketURL: URL
    private let handler: Handler
    private let queue = DispatchQueue(label: "deskveil.ipc", attributes: .concurrent)
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?

    public init(socket: URL, handler: @escaping Handler) {
        socketURL = socket
        self.handler = handler
    }

    public func start() throws {
        try OwnerOnlyFile.ensureDirectory(socketURL.deletingLastPathComponent())
        var address = try IPCSocket.address(for: socketURL.path)
        // A socket file left by a crashed instance blocks bind and is removed. One that still accepts
        // connections belongs to a running controller, and taking it would cut that controller off from the CLI.
        guard !Self.isAnswering(&address) else { throw IPCError.inUse }
        unlink(socketURL.path)
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw IPCError.io("socket: errno \(errno)") }
        let previousMask = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previousMask)
        guard bound == 0, chmod(socketURL.path, 0o600) == 0, listen(descriptor, 8) == 0 else {
            let code = errno
            close(descriptor)
            throw IPCError.io("bind or listen: errno \(code)")
        }
        listener = descriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
    }

    private static func isAnswering(_ address: inout sockaddr_un) -> Bool {
        let probe = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { return false }
        defer { close(probe) }
        IPCSocket.setTimeout(probe, seconds: 1)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        } == 0
    }

    public func stop() {
        // Only a server that bound the socket may remove it.
        guard source != nil else { return }
        source?.cancel()
        source = nil
        listener = -1
        unlink(socketURL.path)
    }

    private func acceptOne() {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        guard IPCSocket.setTimeout(client, seconds: 20) else {
            close(client)
            return
        }
        var uid: uid_t = 0
        var gid: gid_t = 0
        // WHY: File permissions already restrict the socket; the peer check also rejects a root-owned caller
        // acting for another user.
        guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
            close(client)
            return
        }
        queue.async { [handler] in
            guard let line = IPCSocket.readLine(client),
                  let request = try? JSONDecoder().decode(IPCRequest.self, from: line),
                  request.v == VeilResponse.schemaVersion else {
                let reply = VeilResponse.failure(.invalid, .usage, "Malformed request.")
                _ = IPCSocket.writeLine(client, reply.jsonData(pretty: false))
                close(client)
                return
            }
            handler(request) { response in
                _ = IPCSocket.writeLine(client, response.jsonData(pretty: false))
                close(client)
            }
        }
    }
}
