# Changelog

All notable changes to FreeDisplay are documented here.

---

## v2.5 (2026-12-16)

- **Display modes show their refresh rate before you pick them**: every resolution shows its best rate, not only the current one. Behind a USB-C adapter with limited bandwidth, macOS can offer the largest sizes at 30 Hz only, and now you can see that. The resolution in use stays visible in the short list even when it isn't among the four largest (and "Show all" no longer appears when all groups are already shown)
- **Native Login Item (`SMAppService.mainApp`)**: migrated Launch at Login away from the legacy `~/Library/LaunchAgents` plist, fixing macOS 27 Background Task Management / LWCR 10-second restart loops, removing the 5-second manual launch delay, and migrating/cleaning up existing legacy agent plists automatically
- **Portrait monitors & display controls**: portrait/vertical resolutions (e.g. 1080×1920) are no longer filtered out of the mode list; factory color profiles now highlight correctly in Color Profile selection; wake mode restoration runs sequentially and skips mirror targets; `Arrange Displays` visibility and `Set as Main Display` now match mirror/virtual display rules
- **Brightness, DDC & permissions hardening**: fixed software-mode DDC re-probe mismatch during smooth animations, transient `ddcMax = 100` poisoning, and display-ID reuse races across async reads; brightness keys now pass through `Option`/`Command`/`Control` shortcuts, avoid double-stepping on Apple externals in clamshell mode, recreate the tap after wake, and no longer wipe valid Accessibility grants on version bumps
- **Other fixes**: Auto Brightness now immediately responds to sensitivity changes, toggles, and newly connected displays; Preset "Current" match ignores built-in scaling and handles mirrored saved main displays; Virtual Displays respect configured refresh rates; HiDPI cancel detection works on non-English macOS; Gamma quantization produces exact levels and Pause disables when neutral; Update relaunch has a 15 s watchdog and tracks moved app bundles; removed duplicate empty `Resources/Assets.xcassets`

---

## v2.4 (2026-11-08)

One-click updates, a choice of which displays the brightness keys control, monitors behind USB-C adapters and HDMI, steadier DDC brightness, presets that keep their refresh rate.

- **One-click updates**: "Update" in the new-version banner downloads the release, checks its SHA-256 and that it is signed with FreeDisplay's certificate, replaces the app and restarts it, all in a few seconds. No DMG, no Gatekeeper prompt. FreeDisplay also checks for updates every few hours while it runs ("Check for updates automatically" in Settings)
- **The brightness-key permission survives updates**: releases are now signed with a fixed certificate, so macOS keeps the brightness-key permission after an update. Coming from 2.3 or earlier, the permission entries the old builds left behind deny the keys without asking: FreeDisplay now clears its own outdated entries and shows the system permission prompt once (also from Settings → Brightness keys → Open)
- **Choose what the brightness keys control**: Settings → Brightness keys: the display under the pointer (default), the built-in display, all external displays, or all displays together. Without an external display the choice is greyed out (the keys adjust the built-in display) and applies again once one is connected. When the keys need permission, Settings says where to grant it and its Open button asks macOS again and opens the page
- **Monitors behind USB-C adapters**: the mode list now reloads whenever displays change, and again a moment later, so refresh rates a monitor reports only after its adapter has finished connecting show up without pressing refresh. Picking a rate whose mode was renumbered applies the closest rate instead of the first mode of that size. A mode change that reports an error but did apply is no longer forced a second and third time (each attempt blanked the screen behind an adapter). Waking from sleep restores the previous resolution and rate by what they are, not by a mode number the adapter may have reassigned
- **Refresh rates are readable**: 60 Hz and 59.94 Hz (and similar pairs) are labeled separately instead of both showing "60Hz", and the rate buttons wrap onto more rows instead of being squeezed into truncated labels when a monitor lists many rates
- **Brightness no longer stays dimmed by mistake**: when a DDC monitor missed one brightness command (right after waking, connecting or changing resolution), FreeDisplay dimmed it in software to show the change, and that dimming could stay on top of the monitor's own brightness until the app was restarted. It is now cleared as soon as the monitor answers again
- **DDC monitors stay on hardware control**: a monitor whose DDC works no longer drops to software dimming after one missed command (its menu open, switching inputs, re-syncing). The value is sent once more a second later, and only a second miss switches to software dimming. Changing brightness right after a resolution change no longer switches the monitor to software control
- **Presets remember the refresh rate**: a preset now applies the rate it was saved with instead of the highest rate of that resolution, and the "Current" badge takes the rate into account. Presets saved by earlier versions work as before
- **Mode changes are confirmed by what is shown**: after a mode change behind an adapter, FreeDisplay checks the resolution and rate that are now active instead of a mode number the adapter may have reassigned, so a change that did apply is reported as done and the fallback can no longer apply a different mode
- **No duplicate refresh rates**: a monitor that lists the same rate twice (HDMI, at different color depths) shows it once, and the active mode stays highlighted after the monitor renumbers its modes
- **HiDPI is not forced where macOS already scales**: new monitors that already offer scaled HiDPI modes (4K monitors, for example) no longer get an automatic HiDPI override; 1440p monitors still do
- **Lighter panel**: the mode list no longer redraws on every brightness step, the HiDPI row no longer reads a file from disk on every redraw, and the combined brightness slider shows the built-in display's current brightness when the panel opens
- **Diagnostics**: `swift scripts/display-diagnostics.swift` prints each display's identity, modes and link details (`--ddc` also tests a DDC read) for bug reports

---

## v2.3 (2026-10-07)

Fixes and speed-ups from a full review of every file.

- **Brightness drives the right monitor**: on Apple Silicon the monitor matching never worked, so DDC paired monitors with displays by position. With two monitors, or a monitor plus a virtual display, Sidecar or AirPlay screen, a slider could change the wrong screen or fall back to software dimming. Monitors are now matched by their own identity (vendor, model, serial, name)
- **Smoother, faster brightness**: DDC commands no longer queue up behind each other: only the latest value is sent, spaced the way monitors expect, so dragging the slider or holding the brightness keys keeps up. Quick key presses no longer lose steps. Brightness keys keep working while the app is busy (for example during an administrator prompt)
- **Apple displays**: Studio Display, Pro Display XDR and UltraFine now change their own backlight instead of being dimmed in software
- **Night mode and dimming stay on**: arranging displays, changing the main display, opening or closing the lid, switching the color profile, display sleep, resolution changes and waking no longer reset night mode, software dimming or image adjustments (on one display or all), and waking no longer flashes full brightness for a few seconds
- **Calibrated displays**: night mode, dimming and image adjustments now build on a calibrated profile's correction curve instead of replacing it, and quitting or Reset All brings the calibration back
- **Status is accurate**: the DDC / Software / System label is right as soon as the panel opens; a monitor that briefly failed DDC (still waking up) is checked again instead of staying on software dimming until the next sleep; monitors with a 0–255 brightness range reach 100 %; the combined slider follows changes made with the keys, Auto Brightness or presets
- **No state carried to the wrong monitor**: when macOS gives a display ID to another monitor, it no longer inherits the previous monitor's dimming or image adjustments
- **Image adjustments preview live** while you drag, and keyboard changes to sliders apply too
- **Resolution on mirrored displays**: choosing a mode on a display that mirrors another no longer applies a random mode to the source display; it explains where to change it instead
- **HiDPI**: turning HiDPI off keeps other settings in the display's override file (such as a "force RGB" EDID patch) and Apple's own overrides; errors stay visible after the password prompt closes the menu, and a hint explains that new modes appear after reconnecting the display
- **Auto Brightness** can always be turned off (it got stuck on with the lid closed or on Macs without a built-in screen), follows changes smoothly, and polls less often while there is no built-in screen
- **Launch at login**: turning it on no longer restarts FreeDisplay on the spot, and opening the app by hand no longer briefly flashes brightness and night mode while launchd takes over
- **Updates**: the update check runs at launch, and closing the menu no longer cancels it and hides updates for an hour
- **Virtual displays**: deleting one while it is still being created no longer leaves a display running that can't be turned off
- **Faster menu**: sections open and close like in FreeAudio (the panel snaps to its new size and new content fades in, instead of a slow spring that resized the window frame by frame); the panel opens at its final size without jumping; brightness changes no longer redraw the whole display panel; color profiles load from a cache and skip non-display profiles; the resolution list is grouped once; idle timers run less
- **New app icon** in the same style as FreeAudio: a white monitor with a brightness fader on the shared blue-to-purple tile
- **Other**: the stale screen-recording permission text was removed; a deprecated system function Apple may remove can no longer stop the app from launching; Intel Macs use the correct DDC bus and validate replies

**After updating:** if the brightness keys stop working, turn FreeDisplay off and on again in System Settings → Privacy & Security → Accessibility (builds aren't notarized, so macOS asks again after an update). FreeDisplay picks it up without a restart.

---

## v2.2 (2026-10-06)

Display arrangement fix and fixes from a full code review.

- **Arrangement no longer resets**: a hidden "external above built-in" auto-arrange was forced on and re-ran 2 s after every menu open and after mode changes, moving displays back. It is now an opt-in switch in Arrange Displays (off by default, also for existing installs) that turns itself off when you arrange displays by hand, and it lines up several external displays side by side instead of stacking them on one spot
- **Arrangement editor**: dragging snaps the display flush against the nearest edge like System Settings (with a preview outline), keeps it where you dropped it, and applies the whole layout in one step that macOS remembers (also across reconnects and restarts). "Set as main display" keeps the layout instead of swapping positions. Positions are refreshed when you rearrange in System Settings
- **Built-in brightness on Apple Silicon**: the built-in slider, the combined slider and Auto Brightness now work (they read and set the panel through DisplayServices; Auto Brightness used to read 100% all the time)
- **After sleep and at login**: brightness, image adjustments, night mode and resolution are restored even if the menu was never opened, Auto Brightness and auto-created virtual displays start at launch, and DDC is re-detected after wake. Resolution is only restored when it changed during sleep, so a mode picked in System Settings is no longer overwritten on the next wake
- **Image adjustments**: closing the section or Reset All no longer removes the selected color profile or software dimming; adjustments are saved immediately and survive wake/reconnect; Pause keeps night mode and dimming; positive contrast and gain now have an effect; inverted colors respect dimming and night mode
- **External brightness**: no more double dimming when a monitor that once fell back to software brightness works over DDC again; DDC replies are validated; the slider shows the right value after presets, Auto Brightness, the keyboard or the monitor's own buttons
- **HiDPI**: turning HiDPI off for a monitor sticks (it was re-enabled on the next launch or reconnect), and plugging in a monitor never pops an administrator prompt on its own
- **Presets**: the arrangement is restored correctly (all displays, including the built-in, in one step) and the "current" marker tells HiDPI and non-HiDPI modes apart
- **Virtual displays**: each one has its own identity and name, inactive ones can be switched on again from the list, and auto-create no longer skips a display that has the same size as a real monitor
- **Notch**: "Hide notch area" now fills the built-in screen's menu bar row (it landed off-screen, or just below the menu bar, covering the top of the desktop), keeps the menu bar items visible, follows the screen when the arrangement changes, and is remembered across relaunches, sleep and reconnects
- **Other**: brightness keys over displays FreeDisplay can't control (Sidecar, AirPlay) behave normally again; external display names no longer get stuck as "Display N"; update checks point at the real repository; removed unused code (mirroring service, resolution slider, color picker)

---

## v2.1 (2026-10-03)

Crash fixes from a full code review.

- **Resolution fallback crash**: the private `CGSConfigureDisplayMode` was declared and called with a connection ID instead of a `CGDisplayConfigRef`, so CoreGraphics dereferenced a bogus pointer whenever the normal mode switch failed (e.g. around reconnect or wake). Now uses the real signature inside a display configuration transaction
- **Display arrangement crash**: `CGCancelDisplayConfiguration` was called after a failed `CGCompleteDisplayConfiguration`, which already invalidates the configuration (use-after-free), e.g. when auto-arrange runs while an app is full screen
- **Brightness keys**: the event tap no longer leaks one event per media key press (`passUnretained` for pass-through events)
- **DDC**: IOAVService objects that fail the I2C probe are released instead of leaked
- **Hardening**: XPC OSD handlers are explicitly `@Sendable`; HiDPI auto-enable skips FreeDisplay's own virtual displays (no admin prompt on the main thread)

---

## v2.0 (2026-10-02) — Turkish edition

By [@hakanotal](https://github.com/hakanotal).

- **Turkish + English UI**: full Turkish translation (labels, tooltips, alerts, VoiceOver labels); live language switch in Settings → Dil / Language
- **Night mode**: blue light filter (Off / On / Scheduled, overnight ranges, warmth slider, 1.5 s fades), applied through GammaService alongside image adjustments and software brightness
- **macOS 27**: menu panel no longer collapses to the footer, and shrinks back when sections collapse
- **Crash fix**: DDC brightness callbacks and the brightness OSD error handler no longer trap under Swift 6 runtime isolation checks
- **Color profile**: subtitle shows the active ICC profile name (e.g. the monitor's EDID profile) and refreshes on change; the list only offers RGB display-class profiles — applying CMYK/gray/Lab/abstract profiles aborted the app inside SkyLight
- **Auto-restart**: "Launch at login" is now a per-user launchd agent (`~/Library/LaunchAgents/com.freedisplay.app.agent.plist`) with `KeepAlive.SuccessfulExit = false` — relaunches after a crash, not after Quit; the old SMAppService login item is migrated automatically
- **HiDPI**: the first enable/disable makes the monitor's override folder user-writable (one admin prompt); later toggles need no password
- **Menu**: removed built-in "Native Mode" / "HiDPI Mode" preset buttons; Settings switches right-aligned
- **Build & release**: universal (arm64 + x86_64) builds without Xcode (`scripts/build-app-clt.sh`), versioned DMG + SHA-256 (`scripts/build-dmg.sh`), ad-hoc signing instead of the upstream team ID, MIT `LICENSE`

---

## v1.0.0 (2026-03-05)

Initial public release — full-featured BetterDisplay alternative.

### Core Features

- **Display Detection & Menu Bar UI** (Phase 1)
  - Multi-monitor detection (built-in + external)
  - MenuBarExtra-based UI with per-display panels
  - Display identification (visual flash)

- **DDC Brightness & Contrast Control** (Phase 2)
  - IOKit I2C DDC/CI communication
  - Hardware brightness and contrast sliders for external monitors
  - Software gamma brightness for built-in displays

- **Resolution Management & HiDPI** (Phase 3)
  - Resolution list with HiDPI/native/scaled modes
  - HiDPI virtual display creation (CGVirtualDisplay)
  - Resolution slider for quick switching

- **Rotation & Arrangement** (Phase 4)
  - Display rotation: 0°/90°/180°/270°
  - Visual display arrangement editor

- **Color Management** (Phase 5)
  - ICC color profile switching per display
  - Color mode display (8-bit/10-bit, SDR/HDR)

- **Image Adjustment** (Phase 6)
  - Software contrast, gamma, color temperature
  - Per-channel RGB gain control
  - Color inversion

- **Advanced Display Management** (Phase 7)
  - Set primary display
  - Display info panel (resolution, refresh rate, vendor)

- **Screen Mirroring** (Phase 8)
  - Mirror any display to any other display
  - Mirror enable/disable toggle

- **Screen Streaming & Picture-in-Picture** (Phase 9)
  - ScreenCaptureKit-based screen capture
  - Floating PiP window with configurable size and position
  - Stream controls: flip, rotate, scale, crop, opacity, video filters

- **Virtual Display** (Phase 10)
  - Create HiDPI virtual/dummy displays
  - Useful for headless Macs or extending workspace

- **Config Protection & Auto Brightness** (Phase 11)
  - Prevent macOS from resetting display configuration
  - Time-based auto brightness scheduling

- **Notch Management** (Phase 12)
  - Notch overlay show/hide for MacBooks with notch

### Stability & Polish

- **Critical Bug Fixes** (Phase 13)
  - DDC communication reliability improvements
  - CoreGraphics API usage corrections

- **Performance Optimization** (Phase 14)
  - Async display enumeration
  - Reduced UI blocking on IOKit calls

- **UX Improvements** (Phase 15)
  - Improved slider responsiveness
  - Better error states and user feedback

- **Comprehensive Bug Fixes — 134 bugs** (Phase 16)
  - 5 rounds of systematic bug fixing across all features
  - 3 rounds of UI/UX polish
  - Unified hover effects across all views
  - Extracted reusable components: DetailRow, ExpandableRow, ProtectionRowView
  - DisplayDetailView three-group layout
  - Rotation 2×2 grid layout
  - ArrangementView interior/exterior display thumbnail distinction
  - DisplayModeList favorites pinned to top
  - ConfigProtection active protection badge

- **DDC / HiDPI / Notch Targeted Fixes** (Phase 17)
  - CGVirtualDisplay: vendorID must be non-zero
  - CGVirtualDisplay must be created on main thread
  - Bridging header property name corrections
  - One-click display presets completed

- **CG Timeout Protection + Wake Recovery** (Phase 18)
  - CoreGraphics call timeout protection
  - Sleep/wake display state recovery
  - GammaService wake notification handler
  - BrightnessService wake reapplication

### Preset System

- **Display Preset One-Click Switching** (Phase 19)
  - Save full display configuration as named preset
  - Instant restore: resolution, brightness, rotation, color profile
  - Preset management UI (create, rename, delete)

### Release

- **App Icon, DMG Packaging, Launch at Login** (Phase 20)
  - App icon: gradient blue-purple monitor with "F" lettermark
  - DMG installer with Applications shortcut
  - SMAppService-based launch at login (macOS 13+)
  - README, CHANGELOG, release automation script
  - UpdateService pointing to GitHub Releases API
