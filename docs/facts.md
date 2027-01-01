# Verified facts

Design decisions in DeskVeil cite the entries below. Each one was measured, not assumed.

Measured on a MacBook Pro (M4 Max), macOS 27.2.1, Swift 6.4.2 Command Line Tools without Xcode, with the built-in Liquid Retina XDR display and an MSI MPG272UX OLED on DisplayPort.

"Verified" here means API return codes, readbacks and captured pixels. Nobody measured light output, so every statement about what an eye would see is listed under [Not verified](#not-verified). F-31 is the exception: it is what the owner saw.

## Covers and screen capture

**F-01. An opaque `sharingType = .none` window blinds captures of an external display.**
With a full-screen opaque `.none` panel on the OLED, `screencapture -D` and `SCScreenshotManager` both returned an all-black image (144 of 144 sample points `#000000`). The built-in display was not affected. Variants that still returned black: a lower window level, `isOpaque = false` with an opaque `backgroundColor`, and two half-width panels covering the display.

**F-02. A non-opaque window surface filled with black fixes it.**
With `isOpaque = false`, `backgroundColor = .clear` and a content view that fills its bounds with black using `.copy` compositing, both capture paths returned the live desktop on both displays. A control round with `sharingType = .readOnly` captured 144 of 144 black points on both displays, which shows the composited output of that panel is solid black.

**F-03. `sharingType = .none` is honoured by both capture paths on macOS 27.2.1.**
A magenta `.none` panel never appeared in `screencapture -D` or `SCScreenshotManager` output on either display.

**F-26. Menu bar icons are not separate windows on macOS 27.2.1.**
`CGWindowListCopyWindowInfo` listed one full-width `Window Server` window at level 24 per display and no window for any single icon, so the status badge cannot read where the icons end. A badge at level 25 (`.statusBar`) was drawn above the menu bar on both displays.

**F-27. System permission dialogs sit in a space above every window level.**
`UserNotificationCenter`, which draws the microphone, camera and similar dialogs, creates its own space with `CGSSpaceCreate` and raises it to `kSLSSpaceAbsoluteLevelScreenLock - 1` (299 on macOS 27.2.1). Its window reports level 8, yet it was drawn above a panel at `CGShieldingWindowLevel()` and above one at `kCGMaximumWindowLevel`. A panel added to another space at 299 covered the dialog whichever of the two came first, and stayed above it through repeated `orderFrontRegardless`, a frame change and an order-out. With black covers in that space on both displays, `.readOnly` covers captured as black and `.none` covers left `screencapture -D` showing the desktop. A synthetic click still pressed the covered dialog's button. A synthetic click also reached a normal window under the cover, and `SCScreenshotManager` returned the same mean luma on both displays with and without covers. Between two spaces on the same level the window level decides: a level 8 window that a second process put into a later space at 299 stayed below the covers. A new window appears in the window list only after the run loop turns. Measured with `CFUserNotificationCreate` alerts, which the same process draws. The installed app gave the same result in a ten-second veil on both displays: both covers were above the alert, and `desk-veil off` restored every display.

**F-28. The raised covers hide every system dialog tried, but not the privacy dot.**
With `.readOnly` covers up on both displays, so that captures show what a viewer would see, these stayed below the covers: a real microphone request (`UserNotificationCenter`), an Accessibility request (`universalAccessAuthWarn`), an administrator password prompt (`SecurityAgent`), a Touch ID prompt (`coreautha`), a window entering and leaving full screen, and Mission Control. The only lit pixels were the `StatusIndicator` windows of `Window Server` at level 2147483630, the dot about 6 points wide that macOS shows at the top right of each display while something captures the screen or uses the microphone. The cover does not hide it. On an OLED the zero table does (F-31).

**F-29. An explicit `ignoresMouseEvents = false` makes clear pixels swallow clicks.**
With it set on the authentication host, synthetic clicks on the prompt's "Stay Veiled" button through the clear rectangle did nothing in three runs. With the property never set, the click cancelled the prompt in two of two runs, and a click on the black part still did not reach a window underneath.

## Built-in display and keyboard

**F-04. `DisplayServicesSetBrightness(id, 0.0)` holds with auto-brightness on.**
Eight readbacks over 1.5 seconds all returned 0.0. Restoring the saved value read back exactly.

**F-05. `DisplayServicesAmbientLightCompensationEnabled` takes `(CGDirectDisplayID, bool *)` on 27.2.1.**
The single-argument form crashed. DeskVeil does not call this function.

**F-06. `KeyboardBrightnessClient` (CoreBrightness) reads and writes the keyboard backlight.**
`setBrightness:forKeyboard:` changes the stored level, not only the current output.

**F-07. Synthetic events relight an idle-dimmed keyboard.**
After `CGEventPost` the backlight went from 0.0 to its previous level. An agent that posts events keeps waking it, so DeskVeil holds the backlight at 0 on a timer.

**F-08. An idle-dimmed keyboard reads 0.0.**
Saving that reading as the baseline and restoring it later turns the backlight off for good. DeskVeil records the first non-zero reading of a session as the baseline and writes nothing while the reading is 0.

## Gamma

**F-09. An all-zero transfer table is accepted and held per display.**
`CGSetDisplayTransferByTable` with zeros read back as zeros at 0.01 s and 1.2 s. The other display's table was untouched, and `screencapture` output was identical before, during and after.

**F-10. `CGDisplayRestoreColorSyncSettings()` resets every display.**
DeskVeil restores each display from its own saved table and never calls it.

**F-31. On an OLED the pointer and the privacy dot stay lit over the cover and go dark under a zero table.**
On the MPG272UX OLED with version 0.1.7 on macOS 27.3.1, the owner saw both during an ordinary veil (cover only). With `--mode-for <id>=gamma` the owner reported both gone. This is what one person saw on one monitor in one veil; captures cannot show it (F-09). Why the pointer was visible although the hide had returned success is not known. WindowServer logged `Cursor disabled: failed set_cursor_surface` at two of three veil starts that day.

## DDC/CI

**F-11. One external `DCPAVServiceProxy` maps to the monitor through its registry node.**
The display's `IODisplayLocation` (from `CoreDisplay_DisplayCreateInfoDictionary`) ends in `dispext0@…`, and the proxy with `Location = External` sits under `dispext0:dcpav-service-epic:0`. The `Location = Embedded` proxy is the built-in panel.

**F-12. VCP `0x10` and `0xD6` are readable, and `0x10` round-trips.**
Chip address `0x37`, data address `0x51`, framing as in [m1ddc](https://github.com/waydabber/m1ddc) (MIT). Luminance read 5 of 100; power mode read 1 of 5. Writing 4 then 5 to `0x10` read back each time.

**F-13. `0xD6 = 4` for 2 seconds did not look like an unplug to macOS.**
Display lists, bounds, refresh rate and `NSScreen` frames were unchanged at five sample times. No window moved. A read during standby returned 2, not 4.

**F-14. The monitor ignores DDC for a while after waking.**
Reads failed at about 2.4 s and 5 s after `0xD6 = 1` and succeeded at 12 s. DeskVeil does not verify anything over DDC within 12 seconds of a wake.

**F-15. `0xD6 = 5` was never sent.**
It is a hard power-off that can leave a monitor deaf to DDC until someone presses its button. `DDCPolicy` rejects it before any packet is built.

**F-24. The raw EDID of an external monitor is readable without a permission, and DisplayID 2.x can name the panel type.**
On macOS 27.2.1 the registry node `IOPortTransportStateDisplayPort` carries the full EDID, extensions included, in its `EDID` property. Vendor, product and serial at bytes 8 to 15 identify the monitor. A DisplayID 2.x extension may hold a Display Parameters block (`0x21`) whose payload byte 27, bits 6:4, reads 1 for LCD and 2 for OLED ([Linux DRM patch](https://lore.gitlab.freedesktop.org/drm-ai-reviews/20260520021432.1301326-2-chen-yu.chen@amd.com/t/), citing DisplayID v2.1a). The one monitor read here, a P275H2V, has a DisplayID 1.2 extension, which has no such field, so its type still comes from the name or the owner.

**F-25. Dimming an external LCD to `0x10 = 0` holds for a minute and leaves captures and synthetic input working.**
One 75-second veil on macOS 27.2.1 with a P275H2V and the built-in display. The journal recorded a luminance of 38 and a built-in brightness of 0.493. Status stayed `ready` with `luminance_dimmed` past the 60-second check, `screencapture -D` had the same mean value on both displays before and during the veil, and text typed by `cua-driver` arrived. After the reveal the built-in brightness read 0.493 and the journal was empty, so the restore write to the monitor was accepted. The next veil read 38 from the monitor as its new baseline, so the restore had taken effect.

## Input, power and permissions

**F-16. An event tap at the HID location can be created with Accessibility granted.**
Both `.listenOnly` and `.defaultTap` succeeded at `.cghidEventTap`.

**F-17. Synthetic events carry the poster's pid.**
Events posted with `CGEventPost(.cghidEventTap)`, with a nil source and with a `hidSystemState` source, both showed `eventSourceUnixProcessID` equal to the posting process.

**F-18. Power assertions are visible and clean up.**
`PreventUserIdleDisplaySleep` appeared in `pmset -g assertions` under the owning pid, disappeared on release, and an unreleased one disappeared when its process exited.

**F-19. Permissions are per launch path.**
An ad-hoc signed bundle launched through Launch Services reported false for Accessibility, event listening, event posting and Screen Recording. The same binary run as a child of an app that holds those permissions reported true. A shipped build needs its own grants, and a stable signing identity to keep them across rebuilds.

**F-23. System lock notifications and live assertions on macOS 27.2.1.**
During a live 5m26s veil session on macOS 27.2.1 (`pmset -g log`), both `PreventUserIdleDisplaySleep` and `PreventUserIdleSystemSleep` stayed held under DeskVeil's pid with zero idle display-off events. Direct binary inspection of `/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow` confirmed it posts `com.apple.screenIsLocked` / `com.apple.screenIsUnlocked` and sets `CGSSessionScreenIsLocked`, and checks `PreventUserIdleDisplaySleep` before launching Screen Saver. When macOS locked mid-veil without lock-screen handling, the 0.5 s hold timer fought the Lock Screen backlight and wake re-applied the veil after Touch ID unlock; DeskVeil therefore observes lock/resign/display-sleep notifications and `CGSessionCopyCurrentDictionary()` to auto-reveal immediately and refuses to arm while locked.

**F-30. An ordinary hot key registration succeeds while another app holds the keys, and stays silent.**
Measured with two processes on 27.2.1 (26B131). `RegisterEventHotKey` with options 0 returns 0 even while another process holds the same keys with `kEventHotKeyExclusive`, and the key press never arrives until that process lets go. An exclusive owner that starts later silences an existing registration too. An exclusive registration returns `eventHotKeyExistsErr` (-9878) against another exclusive owner and 0 against an ordinary one. In one process, an ordinary registration followed by an exclusive one of the same keys returns -9878, so a probe has to release its own registration first. After a probe, another app's ordinary registration still received the next press. Two owners stay invisible: an ordinary registration of another app, and an event tap that swallows the key before hot keys see it. Registering does not reveal enabled macOS shortcuts either (Shift-Command-5 returned 0); `CopySymbolicHotKeys` lists them, and a failed call is not an empty list. In that list, function, arrow and navigation keys always carry the Fn bit, and a plain F12 is enabled although pressing it triggered nothing.

## Build

**F-20. Display names and DDC routes are available without AppKit.**
`CoreDisplay_DisplayCreateInfoDictionary` returns `DisplayProductName` per locale (`en_US` gives `Color LCD` and `MPG272UX OLED`) in a process that never creates an `NSApplication`.

**F-21. The private entry points resolve through `dlsym`.**
`DisplayServicesGetBrightness`, `DisplayServicesSetBrightness`, `DisplayServicesCanChangeBrightness`, `IOAVServiceCreateWithService`, `IOAVServiceReadI2C`, `IOAVServiceWriteI2C`, `CoreDisplay_DisplayCreateInfoDictionary`, `CGSMainConnectionID`, `CGSSetConnectionProperty` and the `KeyboardBrightnessClient` class all resolved at run time with nothing linked at build time.

**F-22. The Command Line Tools build SwiftUI without Xcode if `@State` is avoided.**
`@State` needs a macro plugin that ships only with Xcode. `SwiftUICore.State` is the same property wrapper and builds. XCTest and the Testing macros are missing too, so tests are a plain executable.

## Not verified

- A zero table held for hours on an OLED, and whether anything loads another table meanwhile. The hold loop reads the table twice a second and writes zeros again. A table another app loads during a veil is replaced by the saved one at the reveal.
- Hiding the pointer again when `CGCursorIsVisible` reads 1 during a veil. The rule is unit-tested; the read is WindowServer's own account and may say hidden while the pointer is lit, as on the OLED in F-31.
- Light output in every mode: the built-in panel at brightness 0, the OLED under the cover, under an all-zero table and in standby, an external LCD at `0x10 = 0`.
- A correction of an external LCD's luminance after something raised it. F-25 only saw it hold.
- Resting external displays (standby after 5 minutes veiled). F-13 covers 2 seconds on one OLED. Not measured: hours of standby, captures and synthetic input during it, wake with several monitors, and whether the monitor runs its pixel maintenance in DDC standby.
- Whether a monitor counts a black signal as idle time for pixel maintenance. ASUS, Samsung and Philips tie it to standby or power-off; none of the pages read mentions a black signal.
- A DisplayID 2.x panel type on real hardware, and the registry node of an HDMI monitor. The parser was tested with constructed bytes.
- Anything longer than 5 minutes of uninterrupted idle soak: AC > 21 minutes (past 10-min `displaysleep` and 20-min default screensaver) and battery > 2 minutes (past 1-min `sleep`), without unrelated assertions.
- The lock-screen auto-reveal fix (`com.apple.screenIsLocked` / `screensDidSleep` / `CGSSessionScreenIsLocked`) on live hardware: the core lock-state rules and brightness readback guard are unit-tested, and the pre-fix symptom was captured in `pmset -g log`, but the fixed build has not yet been installed and exercised through a real lock/unlock cycle.
- The shortcut warnings in the installed app (F-30). The registration code ran against a second process in a test harness; the panel text was rendered in preview.
- That physical input reports pid 0. No hardware event arrived during the measurement window; only the synthetic half was measured.
- Capture paths other than `screencapture -D` and `SCScreenshotManager`: `SCStream`, per-window capture, browser screenshots.
- Why the built-in display is not affected by F-01.
- An actual restart of `UserNotificationCenter` while the veil is up (F-27 imitated it with a second process). The authentication host stays in the normal space, so a permission dialog that appears while the owner authenticates is visible. Raising the host would not help: the dialog opens where the prompt is and shows through the same clear rectangle.
- The complete veil session end to end: covers on real displays, the input shield, hotplug while veiled, Touch ID reveal and crash recovery on real hardware. The parts were measured separately; the assembled app has only been built, bundled and rendered in preview.
- The authentication prompt end to end. The host window sits at the shielding level and clears a rectangle for the system prompt once it finds the prompt's window. Not measured: which process owns that window on 27.2.1 (the code accepts processes under `LocalAuthentication.framework` and `Security.framework`), whether `CGWindowListCopyWindowInfo` lists it without Screen Recording permission. If the window is not found, or more than one candidate window is, the host stays black and physical keys stay blocked, so a password cannot be typed; Touch ID, the 60-second timeout, `8x Command` and `desk-veil off` still work. Also not measured: that the host window becomes key after `NSApp.activate()` in a background menu bar app, and that the prompt takes the keyboard from it.
- That the device-dependent modifier bits (left and right Command, Shift, Option, Control) are set on hardware `flagsChanged` events seen by the tap. Without them the tracker falls back to remembering each key.
- Reaching a monitor by its port alone (`DDCEndpoint.find(route:)`) after standby took it off the display list. F-13 saw the monitor stay on the list. Because multi-monitor standby/wake and endpoint-rebind races remain unverified on hardware, `--mode ddc-standby` is marked experimental in v0.1 while default `auto` uses the black cover on external OLED/LCD panels.
- Two identical monitors. The port-based identity was only exercised with synthetic displays in the core tests.
- That a monitor shows a picture again within the six seconds DeskVeil waits for its DDC power-on before it asks for authentication. A write that succeeds is taken as the monitor being awake.
- Watchdog loss in the middle of a session, and starting a replacement helper.
- That `SetsCursorInBackground` hides the pointer from a background app on 27.2.1. The symbols resolve (F-21), and during one veil the private `CGCursorIsVisible` read 0 with the pointer moved to three places on the external display and one on the built-in. It read 1 with the veil off. That is WindowServer's own account; nobody looked at the panels.
- The pointer during authentication. Showing it is system-wide, so it used to appear on whichever black display it was on. It is now moved to the prompt's display once and hidden again, within about a tenth of a second, whenever it is on another one. The rule is unit-tested; the assembled app has not been watched doing it.
- The menu bar conveniences added for first-run use. None of them was run in the installed app; they were compiled, unit-tested where the rule is pure, and rendered in preview. Not measured: that `SMAppService.mainApp.register()` adds a login item for a self-signed or ad-hoc signed copy and that the app then starts at sign-in; that an accessory app launched from Spotlight or Finder receives `applicationDidBecomeActive` (the first-launch panel depends on it) while `open -g` and a login item do not; that `AXIsProcessTrusted()` turns true in the running process right after the grant, without a restart. The input tap is created per veil (`InputShield.start`), so a grant read as true is used by the next veil.
