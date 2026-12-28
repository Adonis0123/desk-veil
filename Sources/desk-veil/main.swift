import Darwin
import Foundation
import MachO
import VeilCore
import VeilHardware
import VeilProtocol

// The headless half of DeskVeil. It never creates an NSApplication: it either reads the system directly
// (`displays`, `doctor`, `probe`) or talks to the menu bar app over its owner-only socket (`on`, `off`, `status`).

let version = "0.1.2"
let paths = VeilPaths.standard()
let journalStore = JournalStore(file: paths.recovery)

func finish(_ response: VeilResponse, json: Bool) -> Never {
    if json {
        FileHandle.standardOutput.write(response.jsonData())
        FileHandle.standardOutput.write(Data("\n".utf8))
    } else {
        print(humanText(response))
    }
    exit(Int32(response.exit.rawValue))
}

func humanText(_ response: VeilResponse) -> String {
    var lines = ["DeskVeil: \(response.state.rawValue)" + (response.ready ? " (ready)" : "")]
    if let message = response.message { lines.append(message) }
    if response.state != .idle || response.op == .on {
        lines.append("coverage \(response.coverage.rawValue), input \(response.input.rawValue), awake \(response.awake)")
    }
    for display in response.displays {
        let name = display.name.isEmpty ? "(unnamed)" : display.name
        lines.append("  \(display.id)  \(name)  \(display.kind.rawValue)  mode \(display.mode.rawValue)"
            + "  optics \(display.optics.rawValue)  \(display.phase.rawValue)"
            + (display.online ? "" : "  offline") + (display.restore == .pending ? "  restore pending" : ""))
    }
    for check in response.checks {
        let subject = check.id.map { " [\($0)]" } ?? ""
        lines.append("  \(check.result.rawValue.padding(toLength: 7, withPad: " ", startingAt: 0)) \(check.key)\(subject): \(check.reason)")
    }
    return lines.joined(separator: "\n")
}

func kindOverrides() -> [String: DisplayKind] {
    ConfigStore(file: paths.config).load().kinds
}

/// The connected displays. The port map is read so identical monitors resolve as they do in the app, but the
/// CLI never writes it.
func readInventory() -> InventoryReading {
    DisplayInventory.reading(overrides: kindOverrides(), map: DisplayMapStore(file: paths.displayMap))
}

/// Asks the running app. Nil when it is not running.
func askController(_ request: IPCRequest, timeout: Int = 20) -> VeilResponse? {
    do {
        return try IPCClient.send(request, socket: paths.socket, timeout: timeout)
    } catch IPCError.notRunning {
        return nil
    } catch {
        return .failure(request.op, .unavailable, "DeskVeil did not answer: \(error).", state: .unavailable)
    }
}

/// The app bundle this helper ships in (`DeskVeil.app/Contents/Helpers/desk-veil`), if any.
/// Uses `_NSGetExecutablePath` first so invoking a bare `desk-veil` via PATH still locates the enclosing bundle.
func enclosingApp() -> URL? {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    let rawPath: String
    if size > 0 {
        var buffer = [CChar](repeating: 0, count: Int(size))
        if _NSGetExecutablePath(&buffer, &size) == 0 {
            let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            rawPath = String(decoding: bytes, as: UTF8.self)
        } else {
            rawPath = CommandLine.arguments[0]
        }
    } else {
        rawPath = CommandLine.arguments[0]
    }
    let executable = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath()
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return app.pathExtension == "app" ? app : nil
}

func launchController() -> Bool {
    guard let app = enclosingApp() else { return false }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    // -g: start in the background. The app has no Dock icon and must not take focus from the user's work.
    process.arguments = ["-g", app.path]
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return false }
    // A socket file proves nothing: a crashed app leaves one behind. Started means it answers.
    for _ in 0..<60 {
        if let answer = askController(IPCRequest(op: .status), timeout: 1), answer.state != .unavailable { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return false
}

/// What can be said without the app: the display list and the recovery journal. `controller` is the running
/// app's answer, if there is one; a journal that belongs to its armed session is in use, not overdue.
func localSnapshot(_ op: VeilOperation, controller: VeilResponse? = nil) -> (response: VeilResponse, displays: [DisplaySnapshot]) {
    let armedSession = controller.flatMap { $0.state == .idle || $0.state == .pending ? nil : $0.session }
    let recovery = Diagnostics.recovery(store: journalStore, activeSession: armedSession)
    switch readInventory() {
    case .displays(let displays):
        var response = VeilResponse.inactive(op, recovery: recovery.state,
                                             displays: Diagnostics.idleReports(displays, journal: recovery.journal))
        if response.message == nil, displays.isEmpty { response.message = "No displays are connected." }
        return (response, displays)
    case .failed(let code):
        var response = VeilResponse.inactive(op, recovery: recovery.state, checks: [Diagnostics.enumerationCheck(code: code)])
        // A failed query is not an empty desk, and it is not success either.
        if response.exit == .ok { response.exit = .failure }
        response.message = "The display list could not be read."
        return (response, [])
    }
}

func runDisplays() -> VeilResponse {
    if var live = askController(IPCRequest(op: .status), timeout: 3), live.state != .idle, live.exit == .ok {
        live.op = .displays
        return live
    }
    var (response, displays) = localSnapshot(.displays)
    response.checks += Diagnostics.capabilityChecks(displays)
    return response
}

func runDoctor() -> VeilResponse {
    let controller = askController(IPCRequest(op: .status), timeout: 3)
    let local = localSnapshot(.doctor, controller: controller)
    // The running app knows the session: its state, displays and recovery records are taken as they are, and
    // the CLI only adds what it can see from outside. Mixing the app's state with the CLI's reading of the
    // journal would report a normal veil as overdue restores.
    var response: VeilResponse
    if var live = controller, live.state != .unavailable {
        live.op = .doctor
        response = live
        response.checks.append(Check(key: "controller", result: .pass, reason: "running"))
    } else {
        response = local.response
        response.checks.append(Check(key: "controller", result: .na, reason: controller == nil ? "not_running" : "not_answering"))
    }
    response.checks += Diagnostics.systemChecks(subject: "cli")
    response.checks += Diagnostics.capabilityChecks(local.displays)
    return response
}

func runStatus() -> VeilResponse {
    if let live = askController(IPCRequest(op: .status), timeout: 5) { return live }
    var response = localSnapshot(.status).response
    response.checks.append(Check(key: "controller", result: .na, reason: "not_running"))
    return response
}

func runOn(_ request: ArmRequest) -> VeilResponse {
    let message = IPCRequest(on: request)
    if let response = askController(message) { return response }
    if launchController(), let response = askController(message) { return response }
    return .failure(.on, .unavailable, "DeskVeil is not running. Open DeskVeil.app, then run this again.", state: .unavailable)
}

/// True when `pid` is a running DeskVeil app. The name is checked as well, because a pid is reused once its
/// process is gone.
func isLiveController(_ pid: Int32) -> Bool {
    guard pid > 0, kill(pid, 0) == 0 || errno == EPERM else { return false }
    var buffer = [UInt8](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
    let path = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    return URL(fileURLWithPath: path).lastPathComponent == "DeskVeil"
}

func runOff() -> VeilResponse {
    if let response = askController(IPCRequest(op: .off)) { return response }
    // Load the journal once and pass that exact checked snapshot to the restorer, so a controller that starts
    // right after this check cannot have its newly written journal reloaded and cleared out from under it.
    let loaded: RecoveryJournal?
    do {
        loaded = try journalStore.load()
    } catch {
        var response = localSnapshot(.off).response
        response.checks.append(Check(key: "controller", result: .na, reason: "not_running"))
        return response
    }
    switch StandaloneRestoreRule.decide(journal: loaded, isLiveController: isLiveController) {
    case .controllerAlive:
        var response = VeilResponse.failure(
            .off, .unavailable,
            "DeskVeil is running but its control socket does not answer, so its recovery journal was left alone. Use the menu bar icon or the shortcut, or quit DeskVeil and run this again.",
            state: .unavailable
        )
        response.checks = [Check(key: "controller", result: .fail, reason: "controller_alive_socket_unreachable")]
        return response
    case .nothingToRestore:
        var response = localSnapshot(.off).response
        response.checks.append(Check(key: "controller", result: .na, reason: "not_running"))
        if response.exit == .ok { response.message = "Nothing to restore." }
        return response
    case .restore(let snapshot):
        // No controller means no covers and no input shield. Only hardware left behind by a crash can remain,
        // and this checked snapshot says exactly what.
        let outcome = HardwareRestorer.restore(snapshot, paths: paths, ddc: .inline)
        var response = localSnapshot(.off).response
        response.checks.append(Check(key: "controller", result: .na, reason: "not_running"))
        if outcome.superseded {
            response.exit = .unavailable
            response.message = "Another DeskVeil process took over the recovery journal. Run this again."
        } else if outcome.failures > 0 || outcome.inconclusive > 0 {
            response.exit = .recoveryPending
            // An unreadable journal already carries its own explanation.
            if response.state != .pending { response.message = "Some values could not be restored. They remain in the recovery journal." }
        } else if response.exit == .ok {
            response.message = outcome.restored > 0 ? "Restored \(outcome.restored) value(s) from the recovery journal." : "Nothing to restore."
        }
        return response
    }
}

func runProbe(_ options: ProbeOptions) -> VeilResponse {
    if options.live {
        let request = IPCRequest(op: .probe, scope: options.scope.label, mode: options.mode, live: true)
        return askController(request, timeout: 30)
            ?? .failure(.probe, .unavailable, "A live probe needs the menu bar app. Open DeskVeil.app first.", state: .unavailable)
    }
    let controller = askController(IPCRequest(op: .status), timeout: 3)
    var (response, displays) = localSnapshot(.probe, controller: controller)
    // A probe that looked at nothing is not a pass: no display list, no displays and an empty selection all fail.
    guard !response.checks.contains(where: { $0.key == "displays.enumeration" }) else {
        response.exit = .unsupported
        return response
    }
    let selected: Set<String>
    do {
        selected = try StrategyResolver.probeTargets(options.scope, displays: displays)
    } catch StrategyError.emptyInventory {
        return .failure(.probe, .unsupported, "No displays are connected, so there is nothing to probe.")
    } catch StrategyError.noTargets {
        return .failure(.probe, .unsupported, "That selection matches no connected display.")
    } catch {
        return .failure(.probe, .unsupported, "That selection does not match the connected displays.")
    }
    response.scope = options.scope.label
    let capabilities = DisplayInventory.capabilities(of: displays)
    for display in displays where selected.contains(display.id) {
        let caps = capabilities[display.id] ?? DisplayCapabilities()
        let plan = StrategyResolver.plan(options.mode, for: display, caps: caps)
        response.checks.append(Check(
            id: display.id, key: "mode.\(options.mode.rawValue)", result: plan == nil ? .na : .pass,
            reason: plan.map { "optics_\($0.optics.rawValue)" } ?? "unsupported_on_this_display"
        ))
        if display.isAmbiguous {
            response.checks.append(Check(id: display.id, key: "identity", result: .unknown, reason: "identical_monitor_cover_only"))
        }
        if caps.brightness {
            let readable = DisplayBrightness.get(display.cgID) != nil
            response.checks.append(Check(id: display.id, key: "brightness.read", result: readable ? .pass : .fail,
                                         reason: readable ? "readable" : "unreadable"))
        }
        if caps.gamma {
            let readable = DisplayGamma.read(display.cgID) != nil
            response.checks.append(Check(id: display.id, key: "gamma.read", result: readable ? .pass : .fail,
                                         reason: readable ? "readable" : "unreadable"))
        }
        // Reading VCP values sends I2C traffic but changes nothing on the monitor.
        if caps.ddc, let endpoint = DDCEndpoint.find(for: display.cgID) {
            for (key, code) in [("ddc.luminance", DDCPolicy.luminance), ("ddc.power", DDCPolicy.powerMode)] {
                let reason: String
                let result: CheckResult
                switch endpoint.read(code) {
                case .value: (result, reason) = (.pass, "readable")
                case .unsupported: (result, reason) = (.na, "unsupported_by_monitor")
                case nil: (result, reason) = (.unknown, "no_reply")
                }
                response.checks.append(Check(id: display.id, key: key, result: result, reason: reason))
            }
        }
    }
    if displays.contains(where: { $0.isBuiltIn && selected.contains($0.id) }) {
        let level = KeyboardBacklight.lookup().keyboard?.brightness
        response.checks.append(Check(key: "keyboard-backlight.read", result: level == nil ? .na : .pass,
                                     reason: level == nil ? "no_backlit_keyboard" : "readable"))
    }
    return response
}

let invocation: CLIInvocation
do {
    invocation = try CLIParser.parse(Array(CommandLine.arguments.dropFirst()))
} catch let error as CLIError {
    let wantsJSON = CommandLine.arguments.contains("--json")
    if !wantsJSON { FileHandle.standardError.write(Data("desk-veil: \(error.message)\n\n\(CLIParser.usage)\n".utf8)) }
    finish(.failure(.invalid, .usage, error.message), json: wantsJSON)
} catch {
    finish(.failure(.invalid, .usage, "\(error)"), json: false)
}

switch invocation.command {
case .help:
    print(CLIParser.usage)
    exit(0)
case .version:
    print("desk-veil \(version)")
    exit(0)
case .watchdog(let parentPID):
    Watchdog.run(parentPID: parentPID, paths: paths)
case .displays:
    finish(runDisplays(), json: invocation.json)
case .doctor:
    finish(runDoctor(), json: invocation.json)
case .status:
    finish(runStatus(), json: invocation.json)
case .on(let request):
    finish(runOn(request), json: invocation.json)
case .off:
    finish(runOff(), json: invocation.json)
case .probe(let options):
    finish(runProbe(options), json: invocation.json)
}
