import CoreGraphics
import Foundation
import VeilCore

/// Sends DDC power commands for the menu bar app, off the main thread.
///
/// Every monitor has its own serial queue, so one that answers slowly never holds up another, and nothing
/// here blocks the main run loop that the input tap lives on. On a monitor's queue the order is fixed: a
/// standby that was cancelled is skipped, and a wake queued by a reveal always runs after any standby that was
/// queued before it.
///
/// Each job costs one or two I2C transfers of about 70 ms; a wake retries up to three times, 250 ms apart.
public final class DDCCommander: @unchecked Sendable {
    public struct Target: Sendable, Equatable {
        /// Stable per physical monitor: fingerprint plus port.
        public var key: String
        public var cgID: CGDirectDisplayID?
        public var route: String?

        public init(key: String, cgID: CGDirectDisplayID?, route: String?) {
            self.key = key
            self.cgID = cgID
            self.route = route
        }
    }

    public enum Readiness: Sendable, Equatable {
        /// The monitor reports itself powered on. Pass the ticket to `sendStandby`.
        case ready(ticket: Int)
        case cancelled
        /// No answer, or a power state other than on. The monitor is left alone.
        case notPoweredOn
        case noEndpoint
    }

    public enum StandbyOutcome: Sendable, Equatable {
        case sent
        case cancelled
        case failed
    }

    public enum WakeOutcome: Sendable, Equatable {
        case woke
        /// This process never put the monitor into standby, so it was not touched.
        case notNeeded
        case failed
    }

    public enum LuminanceReadiness: Sendable, Equatable {
        case ready(baseline: UInt16, ticket: Int)
        case cancelled
        case notDimmable
        case noEndpoint
    }

    public enum LuminanceOutcome: Sendable, Equatable {
        case sent
        case cancelled
        case failed
    }

    public enum LuminanceCheck: Sendable, Equatable {
        case held
        /// Something raised the backlight. Pass the ticket to `sendLuminanceZero`.
        case raised(ticket: Int)
        case unanswered
        case cancelled
    }

    public enum LuminanceRestoreOutcome: Sendable, Equatable {
        case restored
        case notNeeded
        case failed
    }

    /// `state` and `endpoint` are only touched while holding the commander's lock.
    private final class Lane: @unchecked Sendable {
        let queue: DispatchQueue
        var state = StandbyLane()
        var luminanceState = StandbyLane()
        /// Kept while the monitor is in standby: it may drop off the display list, and then it cannot be
        /// looked up again by display ID.
        var endpoint: DDCEndpoint?
        var luminanceEndpoint: DDCEndpoint?

        init(key: String) {
            queue = DispatchQueue(label: "deskveil.ddc.\(key)", qos: .userInitiated)
        }
    }

    private let lock = NSLock()
    private var lanes: [String: Lane] = [:]
    /// The session as the main thread last described it. Read on a monitor's queue right before a standby.
    private var context = StandbyContext()

    public init() {}

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func lane(_ key: String) -> Lane {
        withLock {
            if let lane = lanes[key] { return lane }
            let lane = Lane(key: key)
            lanes[key] = lane
            return lane
        }
    }

    private static func finish<T: Sendable>(_ value: T, _ completion: @escaping @MainActor @Sendable (T) -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { completion(value) }
        }
    }

    /// Reads the monitor's power state. Standby is only ever requested for a monitor that says it is on, so a
    /// later restore never powers on one that DeskVeil did not put to sleep.
    public func prepareStandby(_ target: Target, completion: @escaping @MainActor @Sendable (Readiness) -> Void) {
        let lane = lane(target.key)
        let ticket = withLock { lane.state.request() }
        lane.queue.async { [self] in
            guard withLock({ lane.state.maySend(ticket: ticket) }) else { return Self.finish(.cancelled, completion) }
            guard let endpoint = target.cgID.flatMap(DDCEndpoint.find(for:)) else {
                return Self.finish(.noEndpoint, completion)
            }
            guard DDCPolicy.mayEnterStandby(from: endpoint.read(DDCPolicy.powerMode)) else {
                return Self.finish(.notPoweredOn, completion)
            }
            withLock { lane.endpoint = endpoint }
            Self.finish(.ready(ticket: ticket), completion)
        }
    }

    /// Tells the commander what the session looks like now. The engine calls this after every change to the
    /// session, the layout, the plans or the watchdog, so a standby already on a queue is judged against the
    /// present, not against the moment it was requested.
    public func publish(_ context: StandbyContext) {
        withLock { self.context = context }
    }

    /// Sends standby. Call it only after the recovery journal lists the standby for this monitor.
    public func sendStandby(_ target: Target, ticket: Int, guard conditions: StandbyGuard,
                            completion: @escaping @MainActor @Sendable (StandbyOutcome) -> Void) {
        let lane = lane(target.key)
        lane.queue.async { [self] in
            // Checked on the queue, right before the bytes go out: a reveal in the meantime voids the ticket,
            // and a display that changed port, left the plan or lost its watchdog fails the conditions. The
            // attempt is marked under the same lock, so a reveal from here on wakes this monitor.
            let endpoint: DDCEndpoint?? = withLock {
                guard conditions.permits(context), lane.state.beginSend(ticket: ticket) else { return nil }
                return .some(lane.endpoint)
            }
            guard let endpoint else { return Self.finish(.cancelled, completion) }
            guard let endpoint else {
                // Nothing was sent, so no wake is owed.
                withLock { lane.state.didWake() }
                return Self.finish(.failed, completion)
            }
            guard endpoint.standby() else { return Self.finish(.failed, completion) }
            withLock { lane.state.didSend() }
            Self.finish(.sent, completion)
        }
    }

    /// Voids every standby or luminance dim that has not gone out yet. Call before queueing restores of a reveal.
    public func cancelPending() {
        withLock {
            lanes.values.forEach {
                $0.state.cancelPending()
                $0.luminanceState.cancelPending()
            }
        }
    }

    public func cancelPending(key: String) {
        withLock {
            lanes[key]?.state.cancelPending()
            lanes[key]?.luminanceState.cancelPending()
        }
    }

    /// The monitors a standby may have reached and that have not been woken since, including one whose write
    /// is on the wire right now. A reveal wakes each of them through the endpoint its lane kept, whether or
    /// not the display list can be read.
    public func attemptedKeys() -> [String] {
        withLock { lanes.filter { $0.value.state.needsWake }.keys.sorted() }
    }

    public func attemptedLuminanceKeys() -> [String] {
        withLock { lanes.filter { $0.value.luminanceState.needsWake }.keys.sorted() }
    }

    /// Reads the monitor's current DDC VCP 0x10 luminance off the main thread.
    public func prepareLuminance(_ target: Target, completion: @escaping @MainActor @Sendable (LuminanceReadiness) -> Void) {
        let lane = lane(target.key)
        let ticket = withLock { lane.luminanceState.request() }
        lane.queue.async { [self] in
            guard withLock({ lane.luminanceState.maySend(ticket: ticket) }) else {
                return Self.finish(.cancelled, completion)
            }
            guard let endpoint = target.cgID.flatMap(DDCEndpoint.find(for:)) else {
                return Self.finish(.noEndpoint, completion)
            }
            guard let baseline = endpoint.readLuminance() else {
                return Self.finish(.notDimmable, completion)
            }
            withLock { lane.luminanceEndpoint = endpoint }
            Self.finish(.ready(baseline: baseline, ticket: ticket), completion)
        }
    }

    /// Writes VCP 0x10 = 0 after the recovery journal has recorded the baseline.
    public func sendLuminanceZero(_ target: Target, ticket: Int, guard conditions: LuminanceGuard,
                                  completion: @escaping @MainActor @Sendable (LuminanceOutcome) -> Void) {
        let lane = lane(target.key)
        lane.queue.async { [self] in
            let endpoint: DDCEndpoint?? = withLock {
                guard conditions.permits(context), lane.luminanceState.beginSend(ticket: ticket) else { return nil }
                return .some(lane.luminanceEndpoint)
            }
            guard let endpoint else { return Self.finish(.cancelled, completion) }
            guard let endpoint else {
                withLock { lane.luminanceState.didWake() }
                return Self.finish(.failed, completion)
            }
            guard endpoint.setLuminance(0) else { return Self.finish(.failed, completion) }
            withLock { lane.luminanceState.didSend() }
            Self.finish(.sent, completion)
        }
    }

    /// Reads the backlight of a monitor that was dimmed. It only reads: lowering it again is a separate write, so
    /// the main thread can check the journal and the watchdog in between.
    public func checkLuminance(_ target: Target, guard conditions: LuminanceGuard,
                               completion: @escaping @MainActor @Sendable (LuminanceCheck) -> Void) {
        let lane = lane(target.key)
        let ticket = withLock { lane.luminanceState.request() }
        lane.queue.async { [self] in
            let endpoint: DDCEndpoint? = withLock {
                guard conditions.permits(context), lane.luminanceState.maySend(ticket: ticket) else { return nil }
                return lane.luminanceEndpoint
            }
            guard let endpoint else { return Self.finish(.cancelled, completion) }
            let reply = endpoint.read(DDCPolicy.luminance)
            if case .value(0, _) = reply { return Self.finish(.held, completion) }
            // The same bounds as for a baseline: a value out of range says nothing about the backlight.
            guard DDCPolicy.dimmableLuminance(from: reply) != nil else { return Self.finish(.unanswered, completion) }
            Self.finish(.raised(ticket: ticket), completion)
        }
    }

    /// Restores the monitor's saved VCP 0x10 luminance on its serial queue (strictly after any queued dim).
    public func restoreLuminance(_ target: Target, value: UInt16, force: Bool,
                                 completion: @escaping @MainActor @Sendable (LuminanceRestoreOutcome) -> Void) {
        let lane = lane(target.key)
        lane.queue.async { [self] in
            guard force || withLock({ lane.luminanceState.needsWake }) else {
                return Self.finish(.notNeeded, completion)
            }
            let cached = withLock { lane.luminanceEndpoint }
            func lookUp() -> DDCEndpoint? {
                target.cgID.flatMap(DDCEndpoint.find(for:)) ?? target.route.flatMap(DDCEndpoint.find(route:))
            }
            for attempt in 0..<3 {
                if attempt > 0 { usleep(250_000) }
                let endpoint = attempt == 0 ? (cached ?? lookUp()) : (lookUp() ?? cached)
                if let endpoint, endpoint.setLuminance(value) {
                    withLock {
                        lane.luminanceState.didWake()
                        lane.luminanceEndpoint = nil
                    }
                    return Self.finish(.restored, completion)
                }
            }
            Self.finish(.failed, completion)
        }
    }

    /// `force` wakes a monitor this process has no record of, for debt read from the journal of an earlier run.
    public func wake(_ target: Target, force: Bool, completion: @escaping @MainActor @Sendable (WakeOutcome) -> Void) {
        let lane = lane(target.key)
        lane.queue.async { [self] in
            guard force || withLock({ lane.state.needsWake }) else { return Self.finish(.notNeeded, completion) }
            // The endpoint kept from the standby reaches a monitor that has since dropped off the display list.
            // A fresh lookup covers the case where that route went stale.
            let cached = withLock { lane.endpoint }
            func lookUp() -> DDCEndpoint? {
                target.cgID.flatMap(DDCEndpoint.find(for:)) ?? target.route.flatMap(DDCEndpoint.find(route:))
            }
            // A monitor leaving standby can miss the first write.
            for attempt in 0..<3 {
                if attempt > 0 { usleep(250_000) }
                let endpoint = attempt == 0 ? (cached ?? lookUp()) : (lookUp() ?? cached)
                if let endpoint, endpoint.wake() {
                    withLock {
                        lane.state.didWake()
                        lane.endpoint = nil
                    }
                    return Self.finish(.woke, completion)
                }
            }
            Self.finish(.failed, completion)
        }
    }
}
