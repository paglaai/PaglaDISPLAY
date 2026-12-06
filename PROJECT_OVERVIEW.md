# PaglaDISPLAY

PaglaDISPLAY is a native macOS menu bar utility for display inventory, layout recovery, workspace window rescue, multi-account sync, and wireless/VNC fallback. The app targets macOS 14 or later (`Swift 6.0`) and supports Apple Silicon and Intel builds.

## Design and architecture

- **UI & Design System:** Built in SwiftUI + AppKit following [PaglaDESIGN v2.2.1](https://github.com/paglaai/PaglaDESIGN/tree/v2.2.1) (`PaglaDesign.swift`), using native `NavigationSplitView` (`SettingsPanel.swift`), `MenuBarExtra` (`PaglaDISPLAY.swift`), `Pagla Sans` typography, and adaptive light/dark tokens.
- **Display, Recovery & Coordination:** CoreGraphics drives display discovery, mode validation, snapshot capture, timed preview confirmation, and best-effort rollback (`DisplayService.swift`, `DisplayTransaction.swift`, `DisplayRecovery.swift`, `Presets.swift`). `BlindStateBaseline` detects when the built-in screen is unusable and zero external displays are awake so UI/Intents avoid blind confirmation modals. `Controls.swift`, `Controls+Transactions.swift`, and `Controls+Integration.swift` coordinate layout transactions, preset/profile sync, and wireless/VNC actions.
- **Workspace & System Control:** `WorkspaceManager.swift` uses `AXUIElement` (explicitly gated on `AXIsProcessTrustedWithOptions`) to gather stray off-screen windows and tile windows (`Left`, `Right`, `Full`, `Center`, `Side-by-Side`). `SystemControl.swift` handles Light/Dark/Auto appearance switching and deep links to macOS System Settings.
- **Multi-Account Shared Profiles:** `SharedProfiles.swift` manages per-account JSON profiles under `/Users/Shared/PaglaDISPLAY/accounts/<username>.json` and LaunchAgent setup without storing shell scripts in shared data.
- **Remote & VNC Fallback:** `AirPlayTargets.swift`, `AirPlayMirroringService.swift`, and `VNCService.swift` manage named wireless targets (e.g., `Living Room TV`), Screen Mirroring UI automation fallback, and local/Tailscale IPv4 + TCP port 5900 readiness probes for `vnc://` access.
- **Automation (`AppIntents`):** `DisplayIntents.swift` and `Presentation.swift` expose background Siri/Shortcuts actions for mirroring, primary display switching, AirPlay connection, VNC checks, appearance, window rescue/tiling, and shared profile sync.
- **Brightness:** `Brightness.swift` queries IOKit only on explicit user request and only through a uniquely matched public display bus, documenting Apple Silicon public DDC/CI limitations clearly.

## Safety and security boundaries

- Keep a usable display or verified VNC fallback available during layout previews; do not promise recovery from an OS hang, process exit, or disconnected cable.
- Never use private CoreDisplay or SkyLight APIs.
- Enforce bounded reads (`64 KB`–`512 KB`), `O_NOFOLLOW` symlink checks, regular-file validation, and strict input/path sanitization across all persisted stores (`SafeFileIO`, `LocalFile`, `ProfileStore`, `PresetLibrary`, `SharedProfileStore`, `AirPlayTargetStore`).
- Gate Accessibility (`AXUIElement`) and AppleEvents (`System Events`) cleanly on user authorization without crashing when denied.
- Keep `*-diagnostics.txt` and personal machine data out of git history and public issues.

## Verification

Use the shared Xcode scheme `PaglaDISPLAY` and unit test target `PaglaDISPLAYTests`:

```sh
xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test
```

To package a Universal (`arm64` + `x86_64`) Release disk image (`dist/PaglaDISPLAY-0.4.1.dmg`) and `.sha256` checksum locally, run `./scripts/build-dmg.sh`. Tagged `v*` releases are also built and published to GitHub Releases via `.github/workflows/release.yml`.

Automated unit tests cover mocked display transactions, blind-state detection, shared profile round-trips and symlink rejection, AirPlay target validation, pure window-tiling/clamp geometry, VNC URL/port formatting, and bounded preset reads. Live hardware behavior (physical monitors, DDC/CI, AirPlay, Screen Sharing) must be verified separately on target hardware.

## Repository metadata

Recommended GitHub topics for `paglaai/PaglaDISPLAY`:
`paglaai`, `macos`, `swiftui`, `display-management`, `apple-silicon`, `appintents`, `accessibility`
