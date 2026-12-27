import Foundation
import VeilCore
import VeilHardware

/// The session supervisor. The menu bar app starts one before it changes any hardware.
///
/// It waits for the app to exit, by process notification and by the inherited pipe closing, and then restores
/// whatever the journal still lists. A normal reveal clears the journal first and sends `bye`, so the watchdog
/// then exits without touching anything.
enum Watchdog {
    static func run(parentPID: Int32, paths: VeilPaths) -> Never {
        // A closed terminal or Ctrl-C aimed at the app must not take the supervisor down with it.
        signal(SIGHUP, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        setsid()

        let queue = kqueue()
        guard queue >= 0 else { exit(9) }
        var parentExit = kevent(ident: UInt(parentPID), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
                                fflags: NOTE_EXIT, data: 0, udata: nil)
        var pipeClosed = kevent(ident: UInt(STDIN_FILENO), filter: Int16(EVFILT_READ), flags: UInt16(EV_ADD),
                                fflags: 0, data: 0, udata: nil)
        // Both watches must be in place before the app is told it is supervised. If either cannot be
        // registered, or the process that started this one is not the one named, nothing is said and the
        // helper exits. The app reads that silence as "no watchdog" and changes no hardware.
        guard kevent(queue, &parentExit, 1, nil, 0, nil) == 0,
              kevent(queue, &pipeClosed, 1, nil, 0, nil) == 0,
              getppid() == parentPID else { exit(9) }

        // Readiness handshake: the app arms hardware only after it has read this line.
        guard "ready\n".withCString({ write(STDOUT_FILENO, $0, 6) }) == 6 else { exit(9) }

        var cleanExit = false
        var waiting = true
        while waiting {
            var event = kevent()
            guard kevent(queue, nil, 0, &event, 1, nil) > 0 else {
                if errno == EINTR { continue }
                break
            }
            if event.filter == Int16(EVFILT_PROC) { break }
            var buffer = [UInt8](repeating: 0, count: 16)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count <= 0 { break }
            if String(decoding: buffer[0..<count], as: UTF8.self).contains("bye") {
                cleanExit = true
                waiting = false
            }
        }
        if cleanExit { exit(0) }

        let store = JournalStore(file: paths.recovery)
        // Transient failures are retried on a short schedule. Persistent ones stay in the journal as debt.
        for delay in [0.2, 0.25, 1.0, 3.0] {
            Thread.sleep(forTimeInterval: delay)
            // Only the journal of the app this helper watched is touched. A newer session's journal has
            // another owner and its own watchdog.
            let journal: RecoveryJournal?
            do {
                journal = try store.load()
            } catch {
                // Unreadable right now is not the same as nothing owed. Try again.
                continue
            }
            guard let journal, journal.ownerPID == parentPID, journal.hasObligations else { exit(0) }
            let outcome = HardwareRestorer.restore(journal, paths: paths, ddc: .inline)
            if outcome.superseded || (outcome.failures == 0 && outcome.inconclusive == 0) { exit(0) }
        }
        exit(7)
    }
}
