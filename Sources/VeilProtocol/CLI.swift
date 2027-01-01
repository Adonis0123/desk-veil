import Foundation
import VeilCore

public struct ProbeOptions: Equatable, Sendable {
    public var scope: VeilScope = .all
    public var mode: BlackoutMode = .auto
    public var live = false

    public init() {}
}

public enum CLICommand: Equatable, Sendable {
    case on(ArmRequest)
    case off
    case status
    case displays
    case doctor
    case probe(ProbeOptions)
    case watchdog(parentPID: Int32)
    case help
    case version
}

public struct CLIInvocation: Equatable, Sendable {
    public var command: CLICommand
    public var json: Bool

    public init(command: CLICommand, json: Bool) {
        self.command = command
        self.json = json
    }
}

public struct CLIError: Error, Equatable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

public enum CLIParser {
    public static let usage = """
    desk-veil: black out every display while the Mac stays unlocked and awake.

    USAGE
      desk-veil on [--displays all|external|builtin|<id>] [--mode <mode>]
                   [--mode-for <id>=<mode>]... [--require-auth] [--json]
      desk-veil off [--json]
      desk-veil status [--json]
      desk-veil displays [--json]
      desk-veil doctor [--json]
      desk-veil probe [--displays all|external|builtin|<id>] [--mode <mode>] [--live] [--json]

    MODES
      auto          brightness 0 on the built-in display, gamma on an OLED, black cover elsewhere (default)
      overlay       black cover only
      brightness    backlight to 0 plus cover (displays with system brightness control)
      gamma         all-zero transfer table plus cover
      ddc-standby   DDC/CI standby plus cover (external displays, opt-in, experimental)

    REVEAL
      Esc           reveal (asks for Touch ID when --require-auth is set)
      8x Command    emergency reveal within 4 seconds, never asks for authentication
      desk-veil off emergency reveal from any shell
    """

    public static func parse(_ arguments: [String]) throws -> CLIInvocation {
        var args = arguments
        guard !args.isEmpty else { return CLIInvocation(command: .help, json: false) }
        let verb = args.removeFirst()

        if verb == "--watchdog" {
            guard args.count == 2, args[0] == "--parent-pid", let pid = Int32(args[1]), pid > 1 else {
                throw CLIError("--watchdog requires --parent-pid <pid>")
            }
            return CLIInvocation(command: .watchdog(parentPID: pid), json: false)
        }

        var json = false
        var scope: VeilScope?
        var mode: BlackoutMode?
        var modeFor: [String: BlackoutMode] = [:]
        var requireAuth = false
        var live = false

        var index = 0
        func value(for flag: String) throws -> String {
            index += 1
            guard index < args.count else { throw CLIError("\(flag) needs a value") }
            return args[index]
        }
        while index < args.count {
            let flag = args[index]
            switch flag {
            case "--json":
                json = true
            case "--displays":
                let raw = try value(for: flag)
                guard let parsed = VeilScope(argument: raw) else {
                    throw CLIError("--displays expects all, external, builtin or a display id, got \(raw)")
                }
                guard scope == nil else { throw CLIError("--displays given twice") }
                scope = parsed
            case "--mode":
                let raw = try value(for: flag)
                guard let parsed = BlackoutMode(rawValue: raw) else { throw CLIError("unknown mode \(raw)") }
                guard mode == nil else { throw CLIError("--mode given twice") }
                mode = parsed
            case "--mode-for":
                let raw = try value(for: flag)
                let parts = raw.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2, VeilScope.isDisplayID(parts[0]), let parsed = BlackoutMode(rawValue: parts[1]) else {
                    throw CLIError("--mode-for expects <id>=<mode>, got \(raw)")
                }
                guard modeFor[parts[0]] == nil else { throw CLIError("duplicate --mode-for for \(parts[0])") }
                modeFor[parts[0]] = parsed
            case "--require-auth":
                requireAuth = true
            case "--live":
                live = true
            default:
                throw CLIError("unknown argument \(flag)")
            }
            index += 1
        }

        func rejectSessionFlags(_ allowed: Set<String>) throws {
            let used: [(String, Bool)] = [
                ("--displays", scope != nil), ("--mode", mode != nil), ("--mode-for", !modeFor.isEmpty),
                ("--require-auth", requireAuth), ("--live", live),
            ]
            for (name, isUsed) in used where isUsed && !allowed.contains(name) {
                throw CLIError("\(name) is not valid for \(verb)")
            }
        }

        let command: CLICommand
        switch verb {
        case "on":
            try rejectSessionFlags(["--displays", "--mode", "--mode-for", "--require-auth"])
            command = .on(ArmRequest(
                scope: scope ?? .all, mode: mode ?? .auto, modeFor: modeFor,
                requireAuth: requireAuth ? true : nil
            ))
        case "off":
            try rejectSessionFlags([])
            command = .off
        case "status":
            try rejectSessionFlags([])
            command = .status
        case "displays":
            try rejectSessionFlags([])
            command = .displays
        case "doctor":
            try rejectSessionFlags([])
            command = .doctor
        case "probe":
            try rejectSessionFlags(["--displays", "--mode", "--live"])
            var options = ProbeOptions()
            options.scope = scope ?? .all
            options.mode = mode ?? .auto
            options.live = live
            command = .probe(options)
        case "help", "--help", "-h":
            try rejectSessionFlags([])
            // Help and version print plain text. Accepting --json here would break the one-object contract.
            guard !json else { throw CLIError("--json is not valid for \(verb)") }
            command = .help
        case "version", "--version":
            try rejectSessionFlags([])
            guard !json else { throw CLIError("--json is not valid for \(verb)") }
            command = .version
        default:
            throw CLIError("unknown command \(verb)")
        }
        return CLIInvocation(command: command, json: json)
    }
}
