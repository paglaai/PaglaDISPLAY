<p align="center">
  <img src="https://raw.githubusercontent.com/paglaai/PaglaDISPLAY/main/App/Assets.xcassets/AppIcon.appiconset/icon-512.png" alt="PaglaDISPLAY icon" width="144">
</p>

<h1 align="center">PaglaDISPLAY</h1>

<p align="center"><strong>A calm, local-first control room for the displays connected to your Mac.</strong></p>

<p align="center">
  <a href="https://github.com/paglaai/PaglaDISPLAY/releases"><img src="https://img.shields.io/badge/macOS-14%2B-0A0A0B?style=flat-square" alt="macOS 14 and later"></a>
  <a href="https://github.com/paglaai/PaglaDISPLAY/releases"><img src="https://img.shields.io/badge/version-0.4-6B7EFF?style=flat-square" alt="Version 0.4"></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-0A0A0B?style=flat-square" alt="MIT license"></a>
  <a href="https://github.com/paglaai/PaglaDESIGN/tree/v2.2.1"><img src="https://img.shields.io/badge/design-PaglaDESIGN_v2.2.1-6B7EFF?style=flat-square" alt="PaglaDESIGN v2.2.1"></a>
</p>

---

PaglaDISPLAY is a native SwiftUI and AppKit menu bar app for seeing connected displays, saving layouts, and previewing changes with a timed confirmation. It uses public macOS frameworks and keeps its settings on the current Mac account.

## Features

| Area | What you can do |
| --- | --- |
| Display status | Inspect connected screens, primary and mirror roles, modes, and supported resolutions. |
| Protected output | Choose a monitor where preview confirmations should appear. |
| Recovery | Save a visible layout per connected monitor set and preview it with a keyboard shortcut. |
| Presets | Name working arrangements and choose a default for each monitor set. |
| Troubleshooting | Compare recent display state with the saved and previous-session observations. |
| Presentation | Temporarily prevent idle display sleep, with a timer and Shortcuts actions. |
| Appearance | Apply a wallpaper in the current account and open related System Settings. |

Display changes run as temporary previews. PaglaDISPLAY checks the result and offers a 15-second confirmation. If the change is not confirmed, it attempts to restore the snapshot. macOS hangs, process exits, and disconnected screens can prevent recovery. Keep a working display connected during a preview.

## Get started

Download the latest installer from [Releases](https://github.com/paglaai/PaglaDISPLAY/releases). Open the disk image, then move PaglaDISPLAY to Applications. The v0.4 installer is also available at [`dist/PaglaDISPLAY-0.4.dmg`](./dist/PaglaDISPLAY-0.4.dmg).

1. Open PaglaDISPLAY from the menu bar and select **Settings**.
2. Check **Overview → Display status** to see the current primary and connected monitors.
3. If you want recovery protection, choose the monitor you can see and save the visible layout.
4. Save named layouts in **Presets**. Preview a preset before setting it as a default.

The keyboard shortcut **⌃⌥⌘4** previews the last saved recovery layout for the currently attached monitors. Shortcuts can be changed in **Settings → Shortcuts**. Global shortcuts work only in a signed-in session.

## Build and test

Requires Xcode and the macOS 14 SDK or later. Open `PaglaDISPLAY.xcodeproj`, select **PaglaDISPLAY → My Mac**, then build and run with **⌘R**. To run the unit suite:

```sh
xcodebuild -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' build test
```

The project has no third-party runtime dependencies. The release build supports Apple silicon and Intel Macs. The included disk image has a local ad hoc signature and is not notarized.

## Design

The interface follows [PaglaDESIGN v2.2.1](https://github.com/paglaai/PaglaDESIGN/tree/v2.2.1), including its Pagla Sans typography and restrained ink-and-paper palette. App code uses MIT. Bundled font and design assets retain their own notices in `App/Fonts/` and `App/PaglaDESIGN-LICENSE.txt`.

## Scope

Display discovery uses CoreGraphics and the supported mode list returned by macOS. External brightness control is available only when a monitor connection exposes a unique public DDC/CI interface. Login layouts are opt-in per account. Wallpaper changes apply only to the signed-in account. The app does not change login-window settings, security settings, or another user's account.

PaglaDISPLAY does not promise that an operating-system hang can be recovered. A real monitor preview, reconnect, sleep assertion, or keyboard recovery should be checked on the target hardware before relying on it.

## Contributing

See [CONTRIBUTING.md](./CONTRIBUTING.md) for build, test, and pull request guidance. Please avoid including machine inventories, account names, serial numbers, or local diagnostic exports in issues.
