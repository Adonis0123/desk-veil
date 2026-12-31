# Agent guide

DeskVeil blacks out every display while the Mac stays unlocked and awake, so local agents keep capturing the screen and posting input. It is a SwiftPM package: a menu bar app (`DeskVeil`) and a headless CLI and watchdog (`desk-veil`) shipped inside the same app bundle.

Facts the design relies on are in `docs/facts.md` as `F-xx`. Cite them, and add a new entry before relying on a new one.

## Commands

| Task | Command |
| --- | --- |
| Core tests | `sh scripts/check-core.sh` |
| Release binaries | `sh scripts/stage.sh` (`make build`) |
| Self-contained install | `sh scripts/install.sh` (`make install`); in tests always `--app-dir <temp> --bin-dir <temp> --no-launch` |
| Uninstall | `sh scripts/uninstall.sh` (`make uninstall`) |
| Script lint | `shellcheck scripts/*.sh` (`make lint`) |
| App bundle | `macos-dev.py --repo . bundle` (from the `macos-app-dev` skill) |
| Panel preview | `macos-dev.py --repo . preview --scene <idle\|active\|degraded\|empty\|builtInOnly\|reconciling\|resting\|settings\|settingsBuiltInOnly\|settingsShortcutHeld\|settingsShortcutMacOS\|indicator\|indicatorCompact> --snapshot <absolute prefix>` |
| Boundary audit | `macos-dev.py --repo . diagnose --strict` |
| Read-only checks | `build/bin.noindex/desk-veil doctor --json`, `displays --json`, `probe --json` |

Without a `DeskVeil Self-Signed Code Signing` identity in the keychain, set `MACOS_APP_SIGN_IDENTITY=-` for an ad-hoc bundle. Creating or importing a certificate is the owner's step.

## Layout

| Target | Holds | May import |
| --- | --- | --- |
| `VeilCore` | Identity, EDID panel type, strategy, external rest and luminance checks, session reducer, input policy, DDC policy and framing, recovery journal, config, onboarding and command-link rules | Foundation |
| `VeilProtocol` | CLI parser, response schema v1, Unix socket client and server | Foundation, `VeilCore` |
| `VeilHardware` | Brightness, keyboard backlight, gamma, DDC, power assertions, restorer, diagnostics | CoreGraphics, IOKit, no AppKit |
| `VeilMac` | Covers, display observer, input shield, shortcuts, authentication, engine | AppKit |
| `DeskVeil` | Menu bar app, panel, preview scenes | SwiftUI |
| `desk-veil` | CLI and watchdog | no AppKit |
| `VeilCoreTests` | Test runner executable | `VeilCore`, `VeilProtocol` |

A rule that can be decided without hardware belongs in `VeilCore` with a test. `VeilMac` and `VeilHardware` only carry it out.

## Invariants

Breaking one of these breaks the product or someone's display. Each has a reason; keep the reason next to the code.

1. **Covers are never opaque.** `isOpaque = false`, `backgroundColor = .clear`, black filled with `.copy`, `sharingType = .none`. An opaque cover makes screen captures of external displays black (F-01, F-02).
2. **Never call `CGDisplayRestoreColorSyncSettings()`.** Restore each display from its saved table (F-10).
3. **Never send VCP `0xD6 = 5`.** `DDCPolicy.validateWrite` is the only gate; do not add a second write path (F-15).
4. **The journal is saved before hardware changes.** `JournalLedger.commit` saves first and publishes after; hardware is changed only for values `ledger` lists (`permitsBrightness`, `permitsGamma`, `permitsStandby`, `permitsKeyboard`). A baseline is recorded once and never overwritten.
5. **Physical input is pid 0, synthetic input is pid > 0.** Synthetic events pass untouched (F-17).
6. **The cursor is hidden once per session**, not once per display.
7. **No permission prompt without a click.** Read permissions with preflight calls. The only request is behind the "Open Accessibility Settings" button.
8. **The CLI never creates an `NSApplication`.** It reads the system directly or talks to the app over the socket.
9. **A preview process is only a canvas.** No status item, shortcut, socket, event tap or hardware access.
10. **`8x Command` and `desk-veil off` never ask for authentication.** They are the way out when Touch ID is unavailable.
11. **The journal file is only touched through `JournalStore`.** Every read, write and delete holds `flock` on `recovery.lock`, never across a hardware call. Every write raises `revision`, and `save`, `amend` and `settle` name the session and revision they last saw (`JournalOwnership`); a mismatch writes nothing. Debt moves to a new session with `adopt`, in one write. A file that cannot be read is an error, never an absent journal. Never unlink `recovery.lock`.
12. **No hardware without a watchdog.** The helper says `ready` only when both its watches are registered. Without it the session runs on covers alone (`StrategyResolver.coverOnly`). If it dies mid-session, every darkening write stops (`isSupervised`) until another one runs; restoring is always allowed.
13. **DDC never runs on the main thread in the app.** `DDCCommander` gives each monitor a serial queue. Standby is sent only to a monitor that reads as powered on and only after the journal lists it, and `StandbyGuard` is checked again on the queue right before the write. The standby debt is cleared only after a wake succeeded. A reveal wakes every lane `attemptedKeys()` lists, with or without a display list. A monitor whose standby was rolled back is quarantined for the session. A dimmed monitor (`0x10 = 0`) is never sent to standby: it ignores DDC after waking (F-14), so its saved luminance could not be written back.
14. **A failed display query is not an empty desk.** `InventoryReading.failed` keeps covers, plans and debt as they are. Only `.displays([])` means nothing is connected.
15. **A display that cannot be attributed is covered, never written to.** Identical monitors are told apart by port (`display-map.json`, `DisplayObligation.route`). `isAmbiguous` displays get no baseline and no restore, values recorded without a port never match a monitor with a known twin, and a monitor is not woken through a port another monitor sits on.
16. **Reports come from what exists.** Coverage is computed from `CoverCoordinator.coveredIDs`, and a backend whose write failed is reported as the cover alone.
17. **An installation-required launch is informational only.** From a disk image or a translocated copy the app starts no engine, journal, shortcut or socket.

## Building without Xcode

- Use `ViewState` (`SwiftUICore.State`), never `@State` (F-22).
- No XCTest, no `@Test`. Add tests as `TestCase` entries in `Tests/VeilCoreTests`; the runner fails when fewer than 20 run.
- Private system entry points are resolved with `dlsym` in `PrivateSymbols.swift`. Do not link private frameworks or add a bridging header.
- Do not run the GUI binary from a shell. Bundle it and launch through Launch Services. The app refuses to start outside a bundle.

## Testing on real displays

Veiling swallows the keyboard and pointer and changes backlight levels. Do it only when the owner asked for it, with `desk-veil off` ready in a second shell or over SSH. Leave nothing behind: no cover, dimmed display, hidden cursor or running process.

## Documentation

- `README.md` and `README.zh-CN.md` stay in sync. Change both in the same edit.
- No machine-local paths, serial numbers or credentials in tracked files.
- `scripts/install.sh` must keep working with macOS and the Command Line Tools alone. It mirrors the kit's `codesign` options (`--options runtime`, helper first); change both together. `Casks/desk-veil.rb` is a reference copy of `Casks/desk-veil.rb.tmpl`.
- When the JSON output changes, update `docs/schema/response.v1.schema.json` and `ResponseValidator` together. Removing or renaming a field needs schema v2.
