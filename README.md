# DeskVeil

English | [简体中文](README.zh-CN.md)

Black out every display while your Mac stays unlocked and awake.

Step away and press `⌃⌥L`, the way you would lock the screen. The displays go black; once Accessibility is granted, the physical keyboard and pointer stop responding to anyone at the desk. The session itself stays unlocked, so local AI agents keep taking screenshots, driving browsers and typing. Press `Esc` and everything is back.

macOS Lock Screen (`⌃⌘Q`) cannot do this: it locks the session, and agents lose the screen with it.

<p align="center">
  <img src="docs/assets/panel-idle.png" width="324" alt="DeskVeil menu bar panel on first run, light appearance">
  <img src="docs/assets/panel-active-dark.png" width="324" alt="DeskVeil menu bar panel while veiled, dark appearance">
</p>

> **Status: v0.1 source preview.** Core tests pass, the panel renders, and display covers, backlight readback and power assertions were observed on Apple silicon ([docs/facts.md](docs/facts.md)). Long idle-soak, Accessibility input-shield, lock-while-veiled, Touch ID, hotplug and crash-recovery hardware tests are not complete yet. Keep a second shell ready on `/Applications/DeskVeil.app/Contents/Helpers/desk-veil off` the first time you try it.

## Install

Needs macOS 26 or later on Apple silicon.

**1. Build from source (available now).** Needs only the Command Line Tools (`xcode-select --install`): no Xcode, no other repository, no certificate setup.

```sh
git clone https://github.com/Adonis0123/desk-veil.git && cd desk-veil && make install
```

This builds, strips local paths, signs and installs `DeskVeil.app` to `/Applications`, links `desk-veil` into `/usr/local/bin` or `/opt/homebrew/bin` (falling back to `~/.local/bin`), and opens the app. `make uninstall` removes both. Options are in [Building from source](#building-from-source).

**2. Ask your coding agent (available now).** Paste this into Claude Code, Codex or a similar agent:

```text
Install DeskVeil from source on this Mac (macOS 26+ on Apple silicon with Command Line Tools).
Clone https://github.com/Adonis0123/desk-veil into a temporary directory, preview with
`make install ARGS="--dry-run"`, then run `make install` without overwriting any unrelated files
and remove the temporary clone afterwards. Verify the install with
`/Applications/DeskVeil.app/Contents/Helpers/desk-veil doctor --json` and show me the output.
Do not veil the displays and do not change any privacy permission for me; remind me of the
optional Accessibility step, Control-Option-L to veil, and Esc to reveal.
```

### After the first tagged release

Prebuilt packages will appear once `v0.1.0` is tagged:

- **Download (with automatic updates):** `DeskVeil.dmg` from [Releases](https://github.com/Adonis0123/desk-veil/releases) (community-signed, not notarized; use System Settings > Privacy & Security > "Open Anyway" on first launch). Release builds embed [Sparkle 2](https://sparkle-project.org/) with Ed25519-signed `appcast.xml` updates: once installed, future releases download in the background and install with one click (**Restart to Update**) without touching Terminal or losing Accessibility permission. Updates never interrupt an active veil session.
- **Homebrew:** `brew install --cask adonis0123/tap/desk-veil` (once the tap is published).

## Daily use

1. Press `⌃⌥L` when you step away, like Screen Lock.
2. The Mac stays unlocked and awake and agents keep working. The built-in display's backlight goes to 0 and an external OLED shows pure black, so its pixels are off.
3. Press `Esc` when you are back.

DeskVeil lives in the menu bar (the crossed-out eye). Its panel has the same button, a **Start at Login** switch and the shortcut setting. You can also open it from Spotlight: type "DeskVeil".

The first time, the panel offers one optional step: **Open Accessibility Settings**. With that permission DeskVeil also blocks the physical keyboard and pointer while veiled. Without it the displays still go black.

| Action | How |
| --- | --- |
| Veil | `⌃⌥L`, the menu bar icon, or `desk-veil on` |
| Reveal | `Esc` |
| Emergency reveal | Press `⌘` 8 times within 4 seconds, or run `desk-veil off` (or `/Applications/DeskVeil.app/Contents/Helpers/desk-veil off`) |
| Start at login | Menu bar icon, Start at Login |
| Auto-veil after inactivity | Menu bar icon, Auto-Veil (`Off`, `1–30 min`; ignores AI agent input when Accessibility is granted and pauses during videos/calls) |
| External LCD backlight dimming | Menu bar icon → Settings → Dim external LCD backlight (DDC `VCP 0x10 = 0`, restored on reveal) |
| Change the shortcut | Menu bar icon → Settings → Shortcut → Change |
| Ask for Touch ID on reveal | Menu bar icon → Settings → Require Touch ID to unlock |
| Automatic updates | Menu bar icon → Settings → Automatic Updates / Check Now (signed release builds) |
| Get the `desk-veil` command | Menu bar icon → Settings → CLI (`desk-veil`) → Install |

### Permissions

| Permission | Needed for | Without it |
| --- | --- | --- |
| Accessibility | Blocking physical input (including accidental `⌃⌘Q`) | The displays still go black, but keys and clicks reach apps behind the cover; the menu says so |
| Screen Recording (optional) | A self-test that captures still show the desktop | The test is skipped and reported as `unknown` |

DeskVeil never asks for a permission by itself. The only request is behind the "Open Accessibility Settings" button.

Without Accessibility, `Esc` is claimed as a global shortcut so that you can still reveal. In that mode DeskVeil cannot tell your `Esc` from one an agent sends.

## What it does

| Display | Default | What you see |
| --- | --- | --- |
| Built-in Apple display | Backlight to 0, keyboard backlight held at 0, black cover | Black |
| External OLED | Black cover | Black, pixels off |
| External LCD | Black cover + DDC minimum luminance (`VCP 0x10 = 0`, when DDC is available and enabled in Settings) | Black picture with backlight dimmed to minimum (no display disconnect or window drift) |
| Unknown or virtual | Black cover | Covered, panel type unverified |

- Works with any number of displays. A display that attaches while veiled is covered at once, and mirrored displays are treated as one surface.
- Screen captures still show the live desktop under the cover, so agents are not blinded.
- Physical keyboard, pointer, scroll and media-key input is blocked once Accessibility is granted. Synthetic input posted by other processes passes through untouched.
- **Keep-awake & Lock Screen boundaries:** While veiled, DeskVeil holds `PreventUserIdleDisplaySleep` and `PreventUserIdleSystemSleep` (verified live against `powerd`), which are designed to block idle display sleep, idle system sleep, screen saver and idle screen lock on AC and battery with the lid open (a long uninterrupted idle soak on macOS 26/27 is not complete yet). While unveiled, macOS obeys your normal sleep and lock settings. Idle assertions do **not** stop lid-close sleep (battery, or AC without an external display), Power/Touch ID button presses, Apple menu Sleep/Lock Screen, low battery, `⌃⌘Q` when Accessibility is off (or under Secure Event Input, which hides keystrokes from event taps), Lock hot corners triggered by an agent pointer, or enterprise MDM policies.
- **Automatic reveal when macOS locks:** If macOS locks, switches users or puts displays to sleep while veiled, DeskVeil immediately reveals and restores brightness, keyboard backlight, cursor and covers, so the macOS Lock Screen stays bright and unlocking returns straight to your desktop. Arming while already locked is refused.
- Original brightness, keyboard backlight, gamma tables and monitor standby are written to a recovery journal before anything changes. A watchdog process restores them if the app crashes or is killed.
- If the watchdog cannot be started, DeskVeil changes no hardware and veils with the black covers alone. If it dies during a session, nothing more is darkened until a new one runs. `status` says so in both cases.
- Two identical monitors are told apart by the port each one is on. If that is not possible, both are covered but neither has its hardware changed, so a saved value can never be restored onto the wrong one.

## Command line

`desk-veil` lives in `DeskVeil.app/Contents/Helpers/`. Homebrew and `make install` link it into your `PATH`; after a download, use **Install CLI** in the panel, which links it to `~/.local/bin/desk-veil`.

```text
desk-veil on [--displays all|external|builtin|<id>] [--mode <mode>]
             [--mode-for <id>=<mode>]... [--require-auth] [--json]
desk-veil off [--json]
desk-veil status [--json]
desk-veil displays [--json]
desk-veil doctor [--json]
desk-veil probe [--displays all|external|builtin|<id>] [--mode <mode>] [--live] [--json]
```

| Command | Effect |
| --- | --- |
| `on` | Veils. Starts the app if needed. |
| `off` | Emergency reveal. If the app is not running, restores hardware from the recovery journal. |
| `status` | Session state, per-display state and checks. |
| `displays` | Connected displays, their ids and the backends each supports. Read-only. |
| `doctor` | Permissions, private-symbol availability and recovery state. Read-only, never prompts. |
| `probe` | Checks that a mode can run on each display. Reads DDC values but changes nothing. Exits 4 when no display is connected or the selection is empty. |
| `probe --live` | Veils for 2 seconds through the running app, then reveals and reports. |

| Mode | Effect | Notes |
| --- | --- | --- |
| `auto` | Table above | Default |
| `overlay` | Black cover only | Works everywhere |
| `brightness` | Backlight to 0 plus cover | Displays macOS can dim |
| `gamma` | All-zero transfer table plus cover | **Experimental.** Restored per display from a saved table; see Known issues for identical monitors |
| `ddc-standby` | DDC/CI standby (`0xD6 = 4`) plus cover | **Experimental.** External monitors, opt-in. Default `auto` already turns OLED pixels off via the black cover without DDC standby. Only sent to a monitor that reports itself powered on; rolled back on detected layout shifts. |

`--mode` falls back to `auto` on displays that cannot run it. `--mode-for` is strict and fails instead. `--mode-for <id>=auto` keeps one display on its default while `--mode` applies to the rest.

A second `on` while veiled succeeds only if it asks for what is already running. One that asks for other displays, another mode or `--require-auth` is refused with exit 8; run `desk-veil off` first.

With `--json`, every command prints one object that follows [docs/schema/response.v1.schema.json](docs/schema/response.v1.schema.json). Check `ready`, not only the exit code: `ready` is true only when every display is veiled, input is blocked, the Mac is held awake and the watchdog is alive.

| Exit | Meaning |
| --- | --- |
| 0 | Done |
| 2 | Invalid arguments |
| 3 | A permission or owner action is missing |
| 4 | Unsupported display, mode or selection |
| 5 | Authentication failed |
| 6 | Veiled but degraded |
| 7 | A restore is pending |
| 8 | The app is not running, is busy, or is veiled with different settings |
| 9 | Hardware or internal failure |

## Security model

DeskVeil is a privacy screen, not a lock.

- The session is unlocked the whole time. Anything with access to it, over SSH, screen sharing or a local agent, works as usual. That is the point.
- By default one `Esc` reveals. Anyone at the keyboard can do it.
- "Require Touch ID to Unlock" (`--require-auth`, **experimental**) makes `Esc` ask for Touch ID or your password. The emergency sequence (`⌘` 8 times) and `desk-veil off` skip that prompt on purpose, so a broken sensor cannot lock you out. Someone who knows the sequence can use it too.
- While the prompt is up, its display stays black except for the prompt itself, and every other display stays veiled. The display gets its backlight back for that time so the prompt can be read, and the prompt is only asked for once that has worked. Physical keys stay blocked until the prompt itself is on screen. Known limitations in v0.1: prompt window detection polls every 100 ms (narrow visual/activation race) and a retry after a failed monitor wake is not fully hardened; see Known issues below and [docs/facts.md](docs/facts.md).
- The emergency sequence needs the Accessibility permission. Without it, the menu names `desk-veil off` as the way out.
- For protection against a person at your desk, lock the Mac.
- An LCD backlight stays on behind a black picture. The output reports this as `content-only`.
- The CLI talks to the app over a Unix socket in an owner-only directory, with a peer uid check. There is no network listener.
- State lives in `~/Library/Application Support/DeskVeil/` (directory `0700`, files `0600`). Output and logs contain display model names and opaque ids, never serial numbers.

DeskVeil uses private macOS interfaces for backlight, keyboard backlight and DDC. They are resolved at run time; if one disappears in a macOS update, `desk-veil doctor` reports it and the black cover keeps working.

## Known issues & experimental options

The default `auto` mode (built-in backlight to 0 + non-opaque black covers on all displays) avoids DDC and gamma writes. The following opt-in features are marked **experimental** in v0.1 source preview:

- `--mode ddc-standby`: endpoint binding, replacement-monitor fallback wake, and failed-write quarantine still have edge cases on rapid hotplug; prefer default `auto` (OLED pixels are already off under pure black).
- `--require-auth` / "Require Touch ID to Unlock": prompt-cutout polling runs at 100 ms and retry handling after a failed DDC wake is still being hardened; unverified on real hardware.
- `--mode gamma` on two identical monitors without distinct port routes: recovery-only discovery can discard twin ambiguity after a hotplug.
- Long idle-soak (>20 min AC / >2 min battery), live Accessibility input tap, lock-while-veiled on real displays, and Gatekeeper DMG verification are not complete yet.

## How it works

```mermaid
flowchart LR
    hotkey["Shortcut, menu, CLI socket"] --> engine["BlackoutEngine"]
    engine --> model["SessionModel (pure reducer)"]
    engine --> journal["Recovery journal"]
    engine --> covers["Non-opaque black covers"]
    engine --> hardware["Brightness, keyboard, gamma, DDC"]
    engine --> shield["Input shield (event tap)"]
    watchdog["desk-veil --watchdog"] -. "app died" .-> journal
    journal --> restorer["HardwareRestorer"]
```

| Module | Role |
| --- | --- |
| `VeilCore` | Decisions without hardware: display identity, strategy, session state, input policy, DDC policy, recovery journal |
| `VeilProtocol` | CLI arguments, JSON schema v1, Unix socket |
| `VeilHardware` | Backlight, keyboard backlight, gamma, DDC, power assertions, restore |
| `VeilMac` | Covers, hotplug, input shield, shortcuts, authentication |
| `DeskVeil` | Menu bar app |
| `desk-veil` | CLI and watchdog. Never creates an `NSApplication`. |

Two details worth knowing:

- **The cover is a non-opaque window filled with black.** An opaque window excluded from capture makes macOS return black screenshots of external displays. See F-01 and F-02 in [docs/facts.md](docs/facts.md).
- **Input is sorted by sender.** Hardware events carry process id 0 and are swallowed. Events posted by a process carry its pid and pass through.

## Building from source

```sh
make install     # build, sign, install DeskVeil.app and link desk-veil
make uninstall   # quit DeskVeil, remove the app and the link
make test        # core invariant tests
make build       # release binaries in build/bin.noindex/
make clean
```

`make install` runs `scripts/install.sh`. Pass options through `ARGS`:

```sh
make install ARGS="--app-dir $HOME/Applications --no-launch"
```

| Option | Effect |
| --- | --- |
| `--app-dir <dir>` | Where `DeskVeil.app` goes. Default `/Applications`. |
| `--bin-dir <dir>` | Where `desk-veil` is linked. Default `/usr/local/bin` or `/opt/homebrew/bin` if writable, otherwise `~/.local/bin`. |
| `--sign <identity>` | Signing identity, or `-` for ad-hoc. Default: `$DESKVEIL_SIGN_IDENTITY`, then a `DeskVeil Self-Signed Code Signing` certificate if the keychain has one, then ad-hoc. |
| `--no-launch` | Do not open the app afterwards. |
| `--dry-run` | Print the steps and change nothing. |

`scripts/uninstall.sh` takes `--app-dir`, `--bin-dir`, `--dry-run` and `--purge-state`, which also removes the settings in `~/Library/Application Support/DeskVeil`.

macOS ties the Accessibility permission to the signature. An ad-hoc build works, but macOS asks for the permission again after each rebuild. A stable identity passed with `--sign` keeps it.

### Releases (maintainers)

Releases are built with [macos-app-kit](https://github.com/Adonis0123/macos-app-kit), which reads `.agents/macos-app.json`: `macos-dev.py bundle` assembles and signs the app, and `macos-release.py prepare-release` produces `DeskVeil.dmg`, the ZIP, `SHA256SUMS.txt` and the Homebrew cask rendered from `Casks/desk-veil.rb.tmpl`. Users never need the kit.

`.github/workflows/ci.yml` runs the tests, `shellcheck` and a release build on `macos-26`. `.github/workflows/release.yml` is a skeleton that drafts a GitHub Release from a `v*` tag; it stays off until `ENABLE_CI_RELEASE=true` and the signing secrets are configured. Note that on a private repository, macOS hosted runners consume GitHub Actions minutes at the macOS multiplier.

## Contributing

Read [AGENTS.md](AGENTS.md) first. It lists the invariants that keep displays recoverable. Measured behaviour goes into [docs/facts.md](docs/facts.md) before code relies on it.

## Acknowledgments

Apple Silicon DDC/CI I2C framing draws on the protocol documented by [m1ddc](https://github.com/waydabber/m1ddc) (MIT).

## License

[MIT](LICENSE)
