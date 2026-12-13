<p align="center">
  <img src="docs/assets/tact-mark.svg" alt="Tact icon" width="88" height="88">
</p>

<h1 align="center">Tact</h1>

<p align="center">
  <strong>Trackpad edge controls for macOS.</strong><br>
  Adjust volume, display brightness, keyboard backlight, and switch apps from the edges of your Mac trackpad.
</p>

<p align="center">
  <a href="https://github.com/CloverHaze/Tact/actions/workflows/ci.yml"><img src="https://github.com/CloverHaze/Tact/actions/workflows/ci.yml/badge.svg" alt="CI status"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-1B1C21?labelColor=2C2F36" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-5.9%2B-FF561D?labelColor=1B1C21" alt="Swift 5.9 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-1B1C21?labelColor=2C2F36" alt="MIT License"></a>
</p>

<p align="center">
  <a href="#overview">Overview</a> &middot;
  <a href="#screenshots">Screenshots</a> &middot;
  <a href="#architecture">Architecture</a> &middot;
  <a href="#quick-start">Quick Start</a> &middot;
  <a href="#compatibility">Compatibility</a> &middot;
  <a href="#development">Development</a>
</p>

---

## Overview

Tact is a lightweight macOS menu bar utility that turns the four edges of your trackpad into tactile, one-finger controls. Before engaging a gesture, it evaluates where your finger landed, how many contacts are pressing, and the direction of travel—keeping everyday pointing and two-finger scrolling uninterrupted.

| Edge | Default Gesture | Double-Tap Action |
| :--- | :--- | :--- |
| **Right** | Slide vertically to adjust volume | Mute / Unmute (restores previous state on second tap) |
| **Left** | Slide vertically to adjust display brightness | Configurable preset (off by default) |
| **Top** | Slide sideways to adjust keyboard backlight | Configurable preset (off by default) |
| **Bottom** | Slide sideways to browse & switch apps *(opt-in)* | Configurable preset |

### Key Features

- **Intent-aware edge detection** — Configurable edge width, sensitivity, side-swapping, and bottom-quarter restriction so palm rests and casual cursor movement do not misfire.
- **Tactile feedback & OSD** — Optional haptic ticks via the trackpad's built-in actuator or system haptic feedback, paired with a minimal on-screen level indicator.
- **Precision & modifier controls** — Choose between `Smooth`, `1%`, `5%`, or `10%` step increments, hold `Shift` mid-slide for temporary fine control, or require an activation key at touchdown.
- **External display support** — Controls built-in displays natively and external Apple Silicon monitors over DDC/CI (`IOAVService`).
- **Event suppression** — Uses a Quartz `CGEventTap` to freeze pointer motion and suppress accidental scrolling while an edge gesture is active.

---

## Screenshots

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/assets/screenshot-onboarding.png" alt="Welcome to Tact onboarding window" width="440"><br>
      <sub><strong>Welcome & Permissions</strong> — Live trackpad detection and Accessibility status</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/assets/screenshot-gestures.png" alt="Tact Gestures settings tab" width="440"><br>
      <sub><strong>Gesture Feel & Presets</strong> — Step sizes, haptic engine, fine control, and double-tap actions</sub>
    </td>
  </tr>
</table>

---

## Architecture

Tact separates pure gesture math from macOS system integration so core state transitions and edge detection can be verified deterministically without hardware.

```mermaid
flowchart LR
    touch["MultitouchSupport"] --> core["TactCore (Pure Swift)"]
    core --> router["GestureCoordinator"]
    router --> levels["Audio · Display · Keyboard"]
    router --> switcher["AppSwitcher"]
    router --> feedback["Haptics & OSD"]
    router --> tap["Quartz CGEventTap"]
    settings["SwiftUI Settings"] --> router
```

### Engineering Highlights

- **Pure Swift gesture core (`TactCore`)** — Touch frame normalization, edge zone geometry, level stepping, app-switch history, and DDC/CI packet framing live in `Packages/TactCore` with zero AppKit or private-API dependencies, covered by 62 unit tests in `TactCoreTests`.
- **Stable permission identity** — Retains the original bundle identifier (`com.haptiker.Haptiker`) and disables `ENABLE_DEBUG_DYLIB` so ad-hoc designated requirement signing preserves macOS Accessibility grants and `UserDefaults` across local rebuilds.
- **Graceful capability probing** — Runtime-loaded frameworks (`MultitouchSupport`, `DisplayServices`, `IOAVService`, `CoreBrightness`) are probed at launch and surfaced in **Settings → About** so missing symbols never crash the app.

### Project Structure

| Path | Purpose |
| :--- | :--- |
| [`Tact/`](Tact/) | macOS app entry point, SwiftUI menu bar & settings, AppKit overlays, system controllers |
| [`Packages/TactCore/`](Packages/TactCore/) | Pure Swift gesture engine, level stepper, preferences, DDC framing, and 62 XCTest cases |
| [`Config/`](Config/) | Shared Xcode build configuration (`Base.xcconfig`) and local signing template |
| [`scripts/`](scripts/) | Build, test, launch, log-streaming, DMG packaging, and release automation |
| [`docs/`](docs/) | Release guide (`releasing.md`) and visual assets |

---

## Download and install

Download the latest **Tact.dmg** from [GitHub Releases](https://github.com/CloverHaze/Tact/releases/latest).

1. Open the downloaded `.dmg` file.
2. Drag **Tact.app** onto the **Applications** shortcut in the installer window.
3. Open Tact from Applications. Grant Accessibility access when macOS prompts you, under **System Settings → Privacy & Security → Accessibility**.

This build is unsigned and not notarized. If macOS blocks the first launch, Control-click (or right-click) Tact in Applications and choose **Open**, then confirm **Open**. You can also use **System Settings → Privacy & Security → Open Anyway**. If the downloaded app still will not open, run:

```sh
xattr -cr /Applications/Tact.app
```

### Requirements

- **macOS 14.0+** (Sonoma or later)
- **Apple Silicon or Intel Mac** (the release is a universal `arm64`/`x86_64` build; Apple Silicon is the primary development target, and Intel hardware behavior has not been verified)

### Build from source

Install **Xcode** and **[Homebrew](https://brew.sh/)**, then run:

```sh
brew install xcodegen
./scripts/build_dmg.sh
```

The app and verified installer image are written to `build/releases/Tact.dmg`. To build and launch the development version instead:

```sh
./scripts/test.sh
./scripts/run.sh
```

1. Click the **Tact** icon in the menu bar.
2. In the **Welcome to Tact** window, grant Access in **System Settings → Privacy & Security → Accessibility** so Tact can suppress pointer motion and scrolling during active edge gestures.
3. Open **Settings → Edge Zones** to inspect and resize active zones, or **Settings → Gestures** to customize step sizes, haptic engine, and double-tap presets.

---

## Compatibility & Known Limitations

- **Intel hardware** — The release contains both `arm64` and `x86_64` slices. Apple Silicon is the primary development target; Tact has not yet been exercised on Intel hardware.
- **External monitors (DDC/CI)** — External monitor brightness and supported digital audio outputs use `IOAVService` DDC/CI on Apple Silicon. Command support varies by display and cable; physical external-monitor verification is pending.
- **Magic Trackpad** — Multi-device touch handling is implemented; physical connect/disconnect behavior on an external Magic Trackpad is pending verification.
- **Public distribution** — GitHub Releases provide an unsigned DMG. Notarized distribution and signed Sparkle update feeds remain a separate, optional process described in [`scripts/release.sh`](scripts/release.sh) and [`docs/releasing.md`](docs/releasing.md).

---

## Development

```sh
./scripts/test.sh       # Run all 62 TactCore unit tests via swift test
./scripts/build.sh      # Regenerate Tact.xcodeproj with XcodeGen and build Debug app
./scripts/build_dmg.sh # Build the universal Release app and package build/releases/Tact.dmg
./scripts/run.sh        # Build Debug, quit running instance, and launch Tact.app
./scripts/logs.sh       # Stream live os_log output for Tact
```

> [!NOTE]
> `Tact.xcodeproj` is generated from [`project.yml`](project.yml) and excluded from version control. Edit `project.yml` rather than modifying the Xcode project directly.

---

## Contributing, Security & License

- **Contributing** — See [`CONTRIBUTING.md`](CONTRIBUTING.md) for testing expectations and hardware verification guidelines.
- **Security** — See [`SECURITY.md`](SECURITY.md) for vulnerability reporting and privacy details (Tact never records keystrokes or screen contents).
- **Changelog** — Track unreleased changes in [`CHANGELOG.md`](CHANGELOG.md).
- **License** — Available under the [MIT License](LICENSE). Uses [Sparkle](https://github.com/sparkle-project/Sparkle) for updates; external DDC/CI transport draws on [m1ddc](https://github.com/waydabber/m1ddc). Third-party notices are in [`Tact/Resources/Notices/`](Tact/Resources/Notices/).
