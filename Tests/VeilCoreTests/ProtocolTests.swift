import Foundation
import VeilCore
import VeilProtocol

private func sampleDisplay(_ id: String, restore: RestoreStatus = .armed, capture: CaptureResult = .pass) -> DisplayReport {
    DisplayReport(id: id, name: "MPG272UX OLED", kind: .oled, target: true, online: true, group: nil,
                  phase: .verified, mode: .overlay, optics: .black, capture: capture, restore: restore)
}

private func readyResponse() -> VeilResponse {
    VeilResponse(
        op: .status, session: RecoveryJournal.newSessionID(), epoch: 3, state: .active, scope: "all",
        coverage: .all, awake: true, input: .active, ready: true,
        displays: [sampleDisplay("d-7ab2845107f2d061")],
        checks: [Check(key: "watchdog", result: .pass, reason: "ok")]
    )
}

let protocolTests: [TestCase] = [
    ("every command line in the README parses", {
        try expectEqual(try CLIParser.parse(["on"]), CLIInvocation(command: .on(ArmRequest()), json: false))
        let complex = try CLIParser.parse([
            "on", "--displays", "external", "--mode", "overlay",
            "--mode-for", "d-7ab2845107f2d061=gamma", "--require-auth", "--json",
        ])
        try expectEqual(complex, CLIInvocation(command: .on(ArmRequest(
            scope: .external, mode: .overlay, modeFor: ["d-7ab2845107f2d061": .gamma], requireAuth: true
        )), json: true))
        try expectEqual(try CLIParser.parse(["status", "--json"]).command, .status)
        try expectEqual(try CLIParser.parse(["off"]).command, .off)
        try expectEqual(try CLIParser.parse(["displays", "--json"]).json, true)
        try expectEqual(try CLIParser.parse(["doctor"]).command, .doctor)
        var probe = ProbeOptions()
        probe.mode = .ddcStandby
        probe.live = true
        try expectEqual(try CLIParser.parse(["probe", "--mode", "ddc-standby", "--live"]).command, .probe(probe))
        try expectEqual(try CLIParser.parse(["--watchdog", "--parent-pid", "4242"]).command, .watchdog(parentPID: 4242))
        try expectEqual(try CLIParser.parse([]).command, .help)
    }),
    ("invalid command lines are rejected with a reason", {
        let bad: [[String]] = [
            ["launch"], ["on", "--mode", "laser"], ["on", "--displays"], ["on", "--displays", "left"],
            ["on", "--mode-for", "d-7ab2845107f2d061"], ["off", "--mode", "gamma"], ["status", "--live"],
            ["on", "--mode-for", "d-7ab2845107f2d061=gamma", "--mode-for", "d-7ab2845107f2d061=overlay"],
            ["--watchdog"], ["--watchdog", "--parent-pid", "1"], ["on", "--mode", "ddc-off"],
        ]
        for arguments in bad {
            do {
                _ = try CLIParser.parse(arguments)
                throw ExpectationFailure(message: "accepted \(arguments)", line: #line)
            } catch is CLIError {}
        }
    }),
    ("a ready response satisfies schema v1", {
        try expectEqual(ResponseValidator.violations(in: readyResponse().jsonData()), [])
        let failure = VeilResponse.failure(.on, .unavailable, "DeskVeil is not running.")
        try expectEqual(ResponseValidator.violations(in: failure.jsonData()), [])
        let text = String(decoding: failure.jsonData(pretty: false), as: UTF8.self)
        try expect(text.contains("\"session\":null"), "session must be present as null")
    }),
    ("the envelope round-trips, including null groups", {
        var response = readyResponse()
        response.displays.append(DisplayReport(
            id: "d-a381023c116dd041", name: "Color LCD", kind: .builtIn, target: true, online: true,
            group: "d-7ab2845107f2d061", phase: .verified, mode: .brightness, optics: .black,
            capture: .unknown, restore: .armed
        ))
        let decoded = try JSONDecoder().decode(VeilResponse.self, from: response.jsonData())
        try expectEqual(decoded, response)
    }),
    ("schema violations are reported: missing keys, bad ids, unknown enum values", {
        var object = try JSONSerialization.jsonObject(with: readyResponse().jsonData()) as! [String: Any]
        object.removeValue(forKey: "coverage")
        var problems = ResponseValidator.violations(in: try JSONSerialization.data(withJSONObject: object))
        try expect(problems.contains("missing coverage"), "\(problems)")

        object = try JSONSerialization.jsonObject(with: readyResponse().jsonData()) as! [String: Any]
        object["state"] = "sleeping"
        object["serial"] = "ABC123"
        problems = ResponseValidator.violations(in: try JSONSerialization.data(withJSONObject: object))
        try expect(problems.contains("unknown key serial"), "\(problems)")
        try expect(problems.contains("a field holds a value outside its enumeration"), "\(problems)")

        var duplicated = readyResponse()
        duplicated.displays.append(duplicated.displays[0])
        try expect(ResponseValidator.violations(in: duplicated.jsonData()).contains("duplicate display id d-7ab2845107f2d061"))
        try expectEqual(ResponseValidator.violations(in: Data("[]".utf8)), ["not a JSON object"])
    }),
    ("ready is refused while degraded, partially covered or owing a restore", {
        var degraded = readyResponse()
        degraded.input = .degraded
        try expect(!ResponseValidator.violations(in: degraded.jsonData()).isEmpty)
        var pending = readyResponse()
        pending.displays = [sampleDisplay("d-7ab2845107f2d061", restore: .pending)]
        try expect(!ResponseValidator.violations(in: pending.jsonData()).isEmpty)
        var blinded = readyResponse()
        blinded.displays = [sampleDisplay("d-7ab2845107f2d061", capture: .fail)]
        try expect(!ResponseValidator.violations(in: blinded.jsonData()).isEmpty)
        var empty = readyResponse()
        empty.displays = []
        try expect(!ResponseValidator.violations(in: empty.jsonData()).isEmpty)
    }),
    ("an IPC request carries the arm request unchanged", {
        let request = ArmRequest(scope: .id("d-7ab2845107f2d061"), mode: .gamma,
                                 modeFor: ["d-7ab2845107f2d061": .overlay], requireAuth: true)
        let wire = try JSONEncoder().encode(IPCRequest(on: request))
        let decoded = try JSONDecoder().decode(IPCRequest.self, from: wire)
        try expectEqual(decoded.armRequest, request)
        var bad = decoded
        bad.scope = "everything"
        try expectEqual(bad.armRequest, nil)
    }),
    ("the socket answers its owner and reports a missing controller", {
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("dv-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("control.sock")
        do {
            _ = try IPCClient.send(IPCRequest(op: .status), socket: socket, timeout: 2)
            throw ExpectationFailure(message: "a missing socket answered", line: #line)
        } catch IPCError.notRunning {}

        let server = IPCServer(socket: socket) { request, reply in
            reply(VeilResponse(op: request.op, state: .idle, message: "pong"))
        }
        try server.start()
        defer { server.stop() }
        try expectEqual(OwnerOnlyFile.permissions(of: socket), 0o600)
        try expectEqual(OwnerOnlyFile.permissions(of: directory), 0o700)
        let response = try IPCClient.send(IPCRequest(op: .status), socket: socket, timeout: 2)
        try expectEqual(response.op, .status)
        try expectEqual(response.message, "pong")
    }),
]
