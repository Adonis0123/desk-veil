<p align="center">
  <img src="docs/icon.svg" width="64" height="64" alt="DeskVeil app icon">
</p>

<h1 align="center">DeskVeil</h1>

<p align="center">
  <a href="README.zh-CN.md">简体中文</a> ·
  <a href="#install">Install</a> ·
  <a href="#daily-use">Daily use</a> ·
  <a href="#what-it-does">What it does</a> ·
  <a href="#command-line">CLI</a> ·
  <a href="#security-model">Security</a>
</p>

<p align="center">
  <strong>Black out every display while your Mac stays unlocked and awake.</strong><br>
  Press <kbd>⌃⌥L</kbd> when you step away, just like Lock Screen. Your displays go black to protect the panel and your desk privacy, while local AI agents keep taking screenshots, driving browsers, and typing. Press <kbd>Esc</kbd> and everything is back.
</p>

<p align="center">
  <a href="#install"><img alt="macOS 26+ Apple silicon" src="https://img.shields.io/badge/macOS-26%2B%20Apple%20silicon-202b43?style=flat&amp;logo=apple&amp;logoColor=white"></a>
  <a href="https://github.com/Adonis0123/desk-veil/actions/workflows/ci.yml"><img alt="macOS build and tests" src="https://github.com/Adonis0123/desk-veil/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Adonis0123/desk-veil/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Adonis0123/desk-veil?style=flat&amp;color=007aff"></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/License-MIT-24736a?style=flat"></a>
</p>

<p align="center">
  <strong><a href="https://github.com/Adonis0123/desk-veil/releases/latest/download/DeskVeil.dmg">↓ macOS disk image (.dmg)</a></strong> · macOS 26+ · Apple silicon · <a href="https://github.com/Adonis0123/desk-veil/releases/latest">Release notes</a> · <a href="#install">macOS setup</a>
</p>

<p align="center">
  <img src="docs/assets/panel-idle.png" width="324" alt="DeskVeil menu bar panel, light appearance">
  <img src="docs/assets/panel-active-dark.png" width="324" alt="DeskVeil menu bar panel while veiled, dark appearance">
</p>

macOS Lock Screen (<kbd>⌃⌘Q</kbd>) locks the session and blinds local AI agents. DeskVeil blacks out every screen without locking the session — turning off Apple built-in Mini-LED backlights, showing pure black pixels on external OLEDs, and dimming external LCD backlights to minimum over DDC/CI.

## Install

Requires **macOS 26 or later** on **Apple silicon**.

The community build is self-signed and has no Apple notarization. **[Download DeskVeil.dmg](https://github.com/Adonis0123/desk-veil/releases/latest/download/DeskVeil.dmg)** directly in **Safari or Chrome** (`DeskVeil-<version>.zip` is strictly for in-app updates). Avoid saving it inside sandboxed Mac App Store versions of Feishu or WeChat — they may set quarantine flag `0x0004`, which can block opening with `-10810` or `Operation not permitted` even after **Open Anyway**. If you hit that error, download again in your browser.

**On macOS 15 and later, you need to approve DeskVeil at first launch** (the community disk image itself is unsigned, though depending on the macOS version it may be blocked too). The alert says “DeskVeil” Not Opened and that Apple could not verify it is free of malware. It means Apple has not checked this file, not that malware was found.

1. Before opening, run `shasum -a 256 "$HOME/Downloads/DeskVeil.dmg"` in Terminal and compare all 64 characters with the **DeskVeil.dmg** line in `SHA256SUMS.txt` on the [matching release page](https://github.com/Adonis0123/desk-veil/releases) (or open `Help 安装帮助.html` inside the disk image to check offline). If they differ, delete the file.
2. Open **DeskVeil.dmg**, drag **DeskVeil.app** into **Applications**, and eject the disk image.
3. Launch **DeskVeil.app** from **Applications**. When macOS says it cannot verify **DeskVeil**, click **Done**. The blue **Move to Trash** button deletes the app.
4. If the checksum matches and you trust this project, open **System Settings → Privacy & Security**, scroll down to **Security**, click **Open Anyway** next to **DeskVeil**, and confirm. Look for the crossed-out eye icon in your menu bar. If macOS blocks `DeskVeil.dmg` too, approve it the same way. See [Apple’s guidance](https://support.apple.com/en-us/102445).

**Stop if the alert says the file is damaged, contains malware, or will damage your Mac.** Do not open that copy.

**Automatic updates:** Release builds embed [Sparkle 2](https://sparkle-project.org/) with Ed25519-signed `appcast.xml` verification. Once installed from `DeskVeil.dmg`, future versions download in the background and install in-place with one click (**Restart**), without reopening Terminal or losing Accessibility permission. Updates never interrupt an active veil session.

<a id="ai-install"></a>
### Install on a Mac with AI

Copy this into Claude Code, Codex, or another assistant. If you get stuck, share only the file name and exact alert wording (remove personal details).

```text
Help me install DeskVeil on my Mac and verify a quick Control-Option-L / Esc test.
Start where I am. Give one action and its expected result, then wait for me.
If my stage is unknown, just ask what I see. Skip steps I already completed.
Guide https://raw.githubusercontent.com/Adonis0123/desk-veil/main/install.md
Use only DeskVeil.dmg from https://github.com/Adonis0123/desk-veil/releases.
“Apple cannot verify” means neither confirmed malware nor confirmed safety.
If that alert is open, first suggest Done to keep the file, then wait.
Check DeskVeil.dmg against that release's SHA256SUMS.txt locally if possible.
Otherwise show me how. Never guess. Ask only for a public release page or
version, never temporary download links, full screenshots or my files.
Stop for unknown origin, mismatch, damage or a threat.
Never bypass protections, remove quarantine (xattr), or ask for passwords.
Leave confirmations and Accessibility prompts to me. Ask before changing my Mac.
```

Prefer compiling locally? See [Building from source](#building-from-source) below.

## Daily use

1. Press <kbd>⌃⌥L</kbd> when you step away, or set **Auto-Veil** (`1–30 min`) on the main panel so DeskVeil steps in automatically when you leave the desk.
2. Your Mac stays unlocked and awake and agents keep working. Built-in displays turn off their backlight, external OLEDs show pure black, and DDC-capable external LCDs dim to minimum backlight.
3. Press <kbd>Esc</kbd> when you are back.

DeskVeil lives in the menu bar (the crossed-out eye icon) and automatically follows your macOS language (English / Simplified Chinese). You can also open the panel from Spotlight by typing “DeskVeil”.

The main panel keeps daily controls compact (**Veil Displays**, **Auto-Veil**, and live per-display protection status). Click the top-right gear icon for **Settings**.

| Action | How |
| --- | --- |
| Veil | <kbd>⌃⌥L</kbd>, **Veil Displays** in the menu bar panel, or `desk-veil on` |
| Reveal | <kbd>Esc</kbd> |
| Emergency reveal | Press <kbd>⌘</kbd> 8 times within 4 seconds, or run `desk-veil off` (or `/Applications/DeskVeil.app/Contents/Helpers/desk-veil off`) |
| Auto-veil after inactivity | Main panel **Auto-Veil** (`Off`, `1–30 min`; ignores AI agent input when Accessibility is granted, pauses during videos/calls for at most 1 hour by default, and warns on macOS sleep-timer conflicts) |
| External LCD backlight dimming | **Settings → Dim external LCD backlight** (on by default; DDC `VCP 0x10 = 0`, checked once a minute, restored on reveal or crash) |
| Rest external displays | **Settings → Rest external displays** (**experimental**, off by default; DDC standby after 5 minutes veiled, woken on reveal) |
| Correct a panel type | **Settings →** the monitor's row **→ OLED / LCD**, when the automatic detection is wrong |
| Block physical input | Main panel **Allow** banner or **Settings → Accessibility → Open** |
| Change the shortcut | **Settings → Shortcut → Change** |
| Ask for Touch ID on reveal | **Settings → Require Touch ID to unlock** |
| Start at login | **Settings → Start at Login** |
| Automatic updates | **Settings → Automatic Updates** / **Software Update → Check Now** (release DMG builds) |
| Install the `desk-veil` CLI | **Settings → CLI (desk-veil) → Install** |

### Permissions

| Permission | Needed for | Without it |
| --- | --- | --- |
| Accessibility (optional) | Blocking physical keyboard & mouse input (including accidental `⌃⌘Q`) and filtering out synthetic AI input during Auto-Veil | Displays still go black and Auto-Veil still works via HID idle time, but physical keys and clicks reach apps behind the cover |
| Screen Recording (optional) | Running the self-test that verifies captures still see the desktop | The self-test is skipped and reported as `unknown` |

DeskVeil never asks for permissions on its own. Accessibility is requested only when you click **Allow** or **Settings → Accessibility → Open**. Without Accessibility, `Esc` is registered as a global shortcut so you can still reveal, though DeskVeil cannot distinguish your `Esc` from a synthetic one.

## What it does

| Display | Default behavior | Optical result |
| --- | --- | --- |
| Built-in Apple display | Backlight to 0, keyboard backlight held at 0, non-opaque black cover | Backlight level 0; light output not measured |
| External OLED | Non-opaque pure black (`#000000`) cover + all-zero gamma table (when its port is known and the watchdog runs), which also turns the pointer and the macOS privacy dot black | Black pixels, which an OLED does not light; light output not measured |
| External LCD | Non-opaque black cover + DDC minimum luminance (`VCP 0x10 = 0`, when DDC is available and enabled in Settings) | Black picture with backlight dimmed to minimum (no display disconnect or window drift) |
| Unknown or virtual | Non-opaque black cover | Covered, panel type unverified |

- Works with any number of displays. Displays attached while veiled are covered immediately, and mirrored displays are treated as one surface.
- macOS permission and password dialogs that appear while veiled are covered too. Reveal the displays to answer them. The small privacy dot macOS shows at the top right while something records the screen or microphone is not visible on a built-in display with its backlight off or on an external OLED with the zero gamma table, so check it after you reveal. It stays visible on other displays, and on an OLED that runs on the cover alone: no watchdog, or a port DeskVeil cannot identify. The panel then reads **Black cover** instead of **Black pixels**.
- Screen captures (`ScreenCaptureKit` / `CGWindowListCreateImage`) still see the live desktop under the cover, so AI agents are not blinded.
- Physical keyboard, pointer, scroll, and media-key input (`PID == 0`) is swallowed once Accessibility is granted, while synthetic input posted by other processes (`PID > 0`) passes untouched.
- **Keep-awake & Lock Screen boundaries:** While veiled, DeskVeil holds `PreventUserIdleDisplaySleep` and `PreventUserIdleSystemSleep` (observed by the maintainer across a 1h20m veil session on AC with active `cua-driver` and browser captures). While unveiled, macOS obeys your normal sleep and lock settings. Idle assertions do **not** prevent lid-close sleep (battery, or AC without an external display), Power/Touch ID button presses, Apple menu Sleep/Lock Screen, low battery, `⌃⌘Q` when Accessibility is off (or under Secure Event Input), Lock hot corners, or enterprise MDM policies.
- **Automatic reveal when macOS locks:** If macOS locks, switches users, or puts displays to sleep while veiled, DeskVeil immediately reveals and restores brightness, keyboard backlight, DDC luminance, cursor, and covers so the Lock Screen stays bright and unlocking lands straight on your desktop. Arming while already locked is refused.
- **Crash recovery:** Original brightness, keyboard backlight, DDC luminance, gamma tables, and monitor standby are saved to an owner-only recovery journal before any hardware changes. A watchdog helper restores them if the app crashes or is killed; without a running watchdog, DeskVeil falls back to black covers alone.
- **Panel care:** A black picture leaves no still image on an OLED to burn in, but the monitor stays powered. Several makers run OLED pixel maintenance only in standby or after power-off, so give an OLED real off time after a long veil. **Rest external displays** sends monitors to standby, but whether that starts their pixel maintenance has not been verified. An LCD at minimum backlight may still be lit, depending on the monitor.
- **Panel type:** Your choice in Settings comes first, then names that mark a virtual display, then the type the monitor declares in its EDID, then its name.
- **Identical monitors:** Two monitors of the same model are distinguished by port route. If they cannot be told apart, both are covered without changing hardware so a baseline can never be restored onto the wrong monitor.

## Command line

`desk-veil` lives in `DeskVeil.app/Contents/Helpers/`. In the menu bar panel, open **Settings → CLI (desk-veil) → Install** to link it into the first writable directory among `/usr/local/bin`, `/opt/homebrew/bin`, or `~/.local/bin`.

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
| `on` | Veils. Starts the app in the background if needed. |
| `off` | Emergency reveal. If the app is not running, restores hardware from the recovery journal. |
| `status` | Session state, per-display state, and checks. |
| `displays` | Connected displays, opaque ids, and supported backends. Read-only. |
| `doctor` | Permissions, private-symbol availability, and recovery state. Read-only, never prompts. |
| `probe` | Checks whether a mode can run on each display without changing state. Exits 4 on empty selection. |
| `probe --live` | Veils for 2 seconds through the running app, then reveals and reports measured state. |

| Mode | Effect | Notes |
| --- | --- | --- |
| `auto` | Table above | Default |
| `overlay` | Black cover only | Works everywhere |
| `brightness` | Backlight to 0 plus cover | Displays macOS can dim |
| `gamma` | All-zero transfer table plus cover | Default on an external OLED whose port is known; **experimental** elsewhere. Restored per display from saved table |
| `ddc-standby` | DDC/CI standby (`0xD6 = 4`) plus cover | **Experimental.** External monitors, opt-in. Rolled back on topology drift. Never writes `0xD6 = 5` (hard off). |

`--mode` falls back to `auto` on displays that cannot run it; `--mode-for` is strict and fails instead. `--mode-for <id>=auto` keeps one display on its default while `--mode` applies to the rest.

With `--json`, every command prints one object matching [docs/schema/response.v1.schema.json](docs/schema/response.v1.schema.json). Check `ready`, not only the exit code: `ready` is true only when every display is veiled, input is blocked, the Mac is held awake, and the watchdog is alive.

| Exit | Meaning |
| --- | --- |
| 0 | Done |
| 2 | Invalid arguments |
| 3 | A permission or owner action is missing |
| 4 | Unsupported display, mode, or selection |
| 5 | Authentication failed |
| 6 | Veiled but degraded |
| 7 | A restore is pending |
| 8 | The app is not running, is busy, or is veiled with different settings |
| 9 | Hardware or internal failure |

## Security model

DeskVeil is a privacy and panel-protection screen, not a security lock.

- The session stays unlocked the whole time so local agents, SSH, and screen sharing keep working.
- By default one `Esc` reveals. Anyone at the keyboard can press it.
- **Settings → Require Touch ID to unlock** (`--require-auth`, **experimental**) makes `Esc` ask for Touch ID or your password. The emergency sequence (`⌘` 8 times) and `desk-veil off` intentionally bypass that prompt so a broken sensor cannot lock you out.
- For true security against someone at your desk, lock your Mac (`⌃⌘Q`).
- The CLI talks to the app over a Unix domain socket in an owner-only directory (`0700`) with a peer `uid` check; there is no network listener.
- State lives in `~/Library/Application Support/DeskVeil/` (`0700` dir, `0600` files). Logs and JSON output contain display model names and opaque hashes, never serial numbers.

DeskVeil resolves private macOS display/backlight/DDC symbols at runtime. If an interface changes in a future macOS update, `desk-veil doctor` reports it and the black cover continues to work.

## Known issues & experimental options

Default `auto` mode uses built-in backlight dimming, non-opaque pure black covers, and optional DDC minimum luminance (`VCP 0x10 = 0`, never disconnecting DisplayPort/HDMI) for external LCDs; on an external OLED it also writes an all-zero gamma table and restores the saved one at the reveal. It never sends DDC standby (`0xD6 = 4`) unless you ask for it or turn on **Rest external displays**. The following opt-in options remain **experimental**:

- `--mode ddc-standby`: rapid hotplug quarantine and replacement-monitor fallback wake still have edge cases; default `auto` already shows black on OLEDs and dims DDC LCDs without risking HPD disconnects.
- **Rest external displays**: long standbys and wakes with several monitors have not been measured. If a monitor rejects standby or the layout changes, it is not sent to standby again in that session. The monitor must sit on a port DeskVeil can identify.
- `--require-auth` / **Require Touch ID to unlock**: prompt-cutout polling runs at 100 ms and retry handling after a failed DDC wake is still being hardened; unverified on real hardware.
- `--mode gamma` on two identical monitors without distinct port routes: recovery-only discovery can lose twin ambiguity after a hotplug. `auto` keeps such monitors on the cover alone.
- Hardware verification status is recorded in [docs/facts.md](docs/facts.md). Built-in backlight control, capture through the cover and a short external LCD dim were measured on macOS 27.2.1. The maintainer also observed a 1h20m AC session with live AI automation, but no measurement of it is recorded there. Light output, long battery sessions, long DDC standby and the Touch ID prompt cutout remain unverified.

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
| `VeilCore` | Hardware-free logic: display identity, strategy, session reducer, auto-veil policy, input policy, DDC policy, recovery journal |
| `VeilProtocol` | CLI parser, JSON schema v1, Unix socket |
| `VeilHardware` | Backlight, keyboard backlight, gamma, DDC, power assertions, restorer |
| `VeilMac` | Non-opaque covers, hotplug observer, input shield, idle auto-veil monitor, shortcuts, authentication |
| `DeskVeil` | Bilingual menu bar app + Sparkle 2 updater |
| `desk-veil` | Headless CLI and crash-recovery watchdog (never creates an `NSApplication`) |

Two key mechanisms:

- **Non-opaque pure-black covers:** An opaque window excluded from capture makes macOS return black screenshots on external displays; a non-opaque clear window filled with `#000000` stays visually pitch black while screen captures see the live desktop beneath (see F-01 / F-02 in [docs/facts.md](docs/facts.md)).
- **Sender-PID input filtering:** Physical HID events carry `PID == 0` and are swallowed; synthetic events posted by AI agents carry `PID > 0` and pass straight through.

## Building from source

Requires macOS 26+ on Apple silicon and Command Line Tools (`xcode-select --install`, no Xcode needed). SwiftPM fetches [Sparkle](https://github.com/sparkle-project/Sparkle) automatically.

```sh
git clone https://github.com/Adonis0123/desk-veil.git
cd desk-veil
make install     # build, strip local paths, sign, install DeskVeil.app and link desk-veil
make uninstall   # quit DeskVeil, remove the app and CLI symlink
make test        # core invariant unit tests
make build       # release binaries in build/bin.noindex/
make clean
```

`make install` runs `scripts/install.sh` (pass options via `ARGS`, e.g. `make install ARGS="--app-dir $HOME/Applications --no-launch"`):

| Option | Effect |
| --- | --- |
| `--app-dir <dir>` | Target directory for `DeskVeil.app` (default `/Applications`). |
| `--bin-dir <dir>` | Directory for the `desk-veil` symlink (default first writable of `/usr/local/bin`, `/opt/homebrew/bin`, `~/.local/bin`). |
| `--sign <identity>` | Signing identity, or `-` for ad-hoc (default: `$DESKVEIL_SIGN_IDENTITY`, local `DeskVeil Self-Signed Code Signing` cert if present, else `-`). |
| `--no-launch` | Install without launching the app. |
| `--dry-run` | Print planned steps without changing anything. |

Source builds without maintainer Sparkle keys run cleanly with in-app updates disabled (showing a **Releases** button in Settings). macOS ties Accessibility permission to the code signature, so ad-hoc rebuilds require re-granting Accessibility unless signed with a stable `--sign` identity.

`scripts/uninstall.sh` supports `--app-dir`, `--bin-dir`, `--dry-run`, and `--purge-state` (which also removes `~/Library/Application Support/DeskVeil`).

### Releases (maintainers)

Community releases are packaged and signed locally with [macos-app-kit](https://github.com/Adonis0123/macos-app-kit) reading `.agents/macos-app.json`: `macos-dev.py bundle` assembles and signs `DeskVeil.app` with `DESKVEIL_SPARKLE_PUBLIC_KEY`, and `macos-release.py` builds the styled `DeskVeil.dmg` (with `packaging/dmg/` background & offline `Help 安装帮助.html`), `DeskVeil-<version>.zip`, Ed25519-signed `appcast.xml`, `SHA256SUMS.txt`, and reference `desk-veil.rb`. Users never need the kit.

## Contributing

Read [AGENTS.md](AGENTS.md) first for the hardware recovery invariants. Measured macOS behavior goes into [docs/facts.md](docs/facts.md) before code relies on it.

## Acknowledgments

Apple Silicon DDC/CI I2C framing draws on [m1ddc](https://github.com/waydabber/m1ddc) (MIT).

## License

[MIT](LICENSE)
