# AGENTS.md — PaglaDISPLAY

> **PaglaDISPLAY** is a native Swift 6 / SwiftUI / AppKit macOS menu bar utility (`macOS 14+`) for display inventory, timed preview recovery, workspace window rescue, shared per-account profiles, and wireless/VNC fallback — built with public Apple frameworks only and zero third-party runtime dependencies.

---

## 1. Constitutional Foundations & Ecosystem Laws

- **Sovereign Naming Law:** Enforce `Pagla + ALL_CAPS_SUFFIX` (`PaglaAI`, `PaglaDESIGN`, `PaglaDISPLAY`, `PaglaSPACE`, `PaglaMLX`, `PaglaROUTER`, `PaglaHUB`, `PaglaEXTENSION`, `PaglaWRITER`, `PaglaGPT`, `PaglaDOC`). Preserve exempt names (`B3K4R`, `KolponaOS`) and lowercase repository/package slugs per `PaglaDESIGN` `D-027`.
- **PaglaDESIGN Authority:** Query the `pagladesign` MCP server before modifying UI tokens (`App/PaglaDesign.swift`), SVG marks, or `README.md`. Never invent hex colors, spacing, or fonts.
- **Superpowers Workflow:** Check and invoke applicable skills (`using-superpowers`, `systematic-debugging`, `test-driven-development`, `verification-before-completion`) before acting or claiming completion.

---

## 2. Karpathy Surgical-Change Discipline (`always_on`)

1. **Think Before Coding:** State assumptions explicitly, inspect existing files before proposing edits, and clarify ambiguities instead of guessing silently.
2. **Simplicity First:** Implement the minimum clean code that solves the exact problem; avoid speculative abstractions or unrequested features.
3. **Surgical Changes:** Touch only lines required for the task; preserve existing style, comments, and unrelated code.
4. **Goal-Driven Execution:** Define verifiable acceptance checks first and confirm every build/test gate passes after the final edit.

---

## 3. Architecture & Entrypoints

- `PaglaDISPLAY.xcodeproj`: Uses `PBXFileSystemSynchronizedRootGroup` for `App/` and `Tests/` (`SWIFT_VERSION = 6.0`, `ENABLE_HARDENED_RUNTIME = YES`).
- `App/`:
  - `PaglaDISPLAY.swift`, `StatusWidget.swift`, `SettingsPanel.swift`, `PaglaDesign.swift` — MenuBarExtra, NavigationSplitView settings, `PaglaDESIGN v2.2.1` tokens & `Pagla Sans` registration.
  - `DisplayService.swift`, `DisplayTransaction.swift`, `DisplayRecovery.swift`, `Presets.swift`, `SessionSafety.swift`, `Preflight.swift` — CoreGraphics topology, 15s preview rollback, blind-state safety.
  - `Controls.swift`, `Controls+Transactions.swift`, `Controls+Integration.swift` — Coordinator state and action dispatch.
  - `WorkspaceManager.swift`, `SystemControl.swift`, `Presentation.swift`, `Brightness.swift`, `DisplayIntents.swift`, `Shortcuts.swift` — `AXUIElement` window rescue/tiling, AppleEvents appearance, IOKit DDC/CI, `AppIntents`.
  - `SharedProfiles.swift`, `Profile.swift`, `ProfileViews.swift`, `LoginLayout.swift`, `AirPlayTargets.swift`, `AirPlayMirroringService.swift`, `VNCService.swift` — Shared account sync and wireless/Tailscale `vnc://` fallback.
- `Tests/`: Mocked unit test suites (`74` tests covering topology, geometry, blind-state, symlinks/`O_NOFOLLOW`, bounded I/O, and VNC probes).
- `scripts/build-dmg.sh` & `.github/workflows/`: Ad-hoc signed Universal (`arm64` + `x86_64`) DMG packaging and Xcode CI/Release workflows.

---

## 4. Safety & Release Boundaries

- **Ad-Hoc Open-Source Distribution Only:** Package exclusively with `codesign --sign -` via `./scripts/build-dmg.sh`. Never add Apple Developer ID, `notarytool`, or Mac App Store distribution paths.
- **Toolchain Compatibility:** All Swift code must compile cleanly under both local Xcode and GitHub Actions `Xcode_16.4` (`Swift 6.1.2`) / `Xcode_27.2`. Avoid unapplied `@MainActor` method tear-offs in `Binding(get:set:)` expressions.
- **Public APIs & Hardened I/O:** Never use private `CoreDisplay` or `SkyLight` APIs. Preserve `O_NOFOLLOW`, regular-file/permission checks, bounded reads, and macOS Trash (`FileManager.default.trashItem`) — never `rm -rf`.
- **Privacy Hygiene:** Never commit `*-diagnostics.txt`, user account names, serial numbers, or private/Tailscale IPs.

---

## 5. Verification Commands

```sh
# Build & run unit tests (74 tests)
xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test

# Universal Release build check
xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -configuration Release -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build

# Build & verify ad-hoc Universal DMG + SHA-256 checksum
./scripts/build-dmg.sh
```
