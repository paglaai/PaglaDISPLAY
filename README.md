<p align="center">
  <a href="https://github.com/paglaai/PaglaDISPLAY">
    <img src="./brand/pagladisplay-wordmark.svg" alt="PaglaDISPLAY Wordmark" width="460">
  </a>
</p>

<h1 align="center">PaglaDISPLAY</h1>

<p align="center"><strong>A calm, local-first control room for the displays connected to your Mac.</strong></p>

<p align="center">
  <a href="https://github.com/paglaai/PaglaDISPLAY/actions/workflows/ci.yml"><img src="https://github.com/paglaai/PaglaDISPLAY/actions/workflows/ci.yml/badge.svg" alt="CI Status"></a>
  <a href="https://github.com/paglaai/PaglaDISPLAY/releases"><img src="https://img.shields.io/badge/macOS-14%2B-0A0A0B?style=flat-square" alt="macOS 14 and later"></a>
  <a href="https://github.com/paglaai/PaglaDISPLAY/releases"><img src="https://img.shields.io/badge/version-0.4.1-6B7EFF?style=flat-square" alt="Version 0.4.1"></a>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/license-MIT-0A0A0B?style=flat-square" alt="MIT license"></a>
  <a href="https://github.com/paglaai/PaglaDESIGN/tree/v2.2.1"><img src="https://img.shields.io/badge/design-PaglaDESIGN_v2.2.1-6B7EFF?style=flat-square" alt="PaglaDESIGN v2.2.1"></a>
</p>

---

PaglaDISPLAY is a native SwiftUI and AppKit menu bar utility for inspecting connected displays, managing workspace layouts, and previewing display changes safely with timed confirmation. Built with public macOS frameworks, it runs local-first with zero third-party runtime dependencies.

## Architecture

```
MenuBarExtra / Settings / AppIntents / Global Shortcut (⌃⌥⌘4)
                              │
                              ▼
             Controls (Transaction & Integration Coordinator)
        ┌─────────────────────┼─────────────────────┐
        ▼                     ▼                     ▼
  DisplayService      WorkspaceManager      AirPlay & VNC Service
  (CoreGraphics)        (AXUIElement)      (Targets · Port 5900)
        │                     │                     │
        ▼                     ▼                     ▼
 DisplayTransaction    Window Rescue &      SharedProfiles Store
 (15s Timed Rollback)  Layout Tiling        (/Users/Shared · O_NOFOLLOW)
```

## Features

| Area | What you can do |
| --- | --- |
| Overview & Blind-State Baseline | Inspect connected screens, primary and mirror roles, and detect when no usable screen is awake so blind previews are avoided. |
| Displays & Protected Output | View logical/pixel modes, choose a protected monitor for preview confirmations, and adjust external DDC/CI brightness where exposed. |
| Workspace & Window Rescue | Gather off-screen windows back onto the visible display, tile windows (Left, Right, Full, Center, Side-by-Side), toggle Light/Dark/Auto system appearance, and jump to Zoom or Display settings. |
| Presets & Recovery | Save named layouts per connected monitor set, set defaults, and preview the last visible layout anytime with **⌃⌥⌘4**. |
| Remote & TV Fallback | Save named AirPlay / SmartThings targets (such as `Living Room TV`) for 1-click Screen Mirroring, and check local or Tailscale `vnc://` Screen Sharing readiness on port 5900. |
| Multi-Account Sync | Store validated per-account profiles under `/Users/Shared/PaglaDISPLAY` (preferred display/mode, headless safe mode, appearance, wallpaper, screensaver note) with optional LaunchAgent sync on login/session resume. |
| Shortcuts & Siri | Automate mirroring, primary switching, AirPlay targets, VNC checks, window rescue/tiling, appearance, presentation sleep assertions, and account profile sync via `AppIntents`. |
| Session Safety | Compare live display topology against the last confirmed layout and previous-session observations. |

Display changes run as temporary previews with a 15-second confirmation window. If the change is not confirmed, PaglaDISPLAY attempts to restore the prior snapshot. Operating system hangs, process exits, or unplugged cables can still prevent automatic recovery—keep a usable display or VNC fallback available when changing layouts.

## Get started

Download the latest Universal (`arm64` + `x86_64`) disk image (`PaglaDISPLAY-0.4.1.dmg`) and `.sha256` checksum from [Releases](https://github.com/paglaai/PaglaDISPLAY/releases), verify the checksum if desired, open the disk image, and drag PaglaDISPLAY to **Applications**. The app is ad-hoc signed. If macOS blocks its first launch, open **System Settings → Privacy & Security** and choose **Open Anyway** for PaglaDISPLAY, or inspect the source and build it locally.

1. Open **PaglaDISPLAY** from the menu bar and choose **Settings…**.
2. Review **Overview** to confirm connected displays and blind-state status.
3. Under **Displays** and **Presets**, save a confirmed layout before setting a default.
4. Under **Workspace** or **Remote & TV**, optionally grant **Accessibility** (for window rescue/tiling and AirPlay menu automation) or **Automation** (for Light/Dark System Events switching).

The global shortcut **⌃⌥⌘4** previews the last saved recovery layout for the attached monitors and can be customized under **Settings → Shortcuts**.

## Build and test

Requires Xcode 16+ and the macOS 14 SDK or later. Open `PaglaDISPLAY.xcodeproj`, select **PaglaDISPLAY → My Mac**, and press **⌘R**.

To build and run the automated unit test suite from the terminal:

```sh
xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test
```

The project has no third-party dependencies. Release builds enable Hardened Runtime (with minimal AppleEvents entitlement in `App/PaglaDISPLAY.entitlements`) and support Apple Silicon and Intel Macs. To build a Universal Release disk image locally with an ad-hoc signature, run:

```sh
./scripts/build-dmg.sh
```

This writes `dist/PaglaDISPLAY-0.4.1.dmg` and `dist/PaglaDISPLAY-0.4.1.dmg.sha256`.

## Design

The interface implements [PaglaDESIGN v2.2.1](https://github.com/paglaai/PaglaDESIGN/tree/v2.2.1) using native `NavigationSplitView`, `Pagla Sans` typography, and an adaptive ink-and-paper palette with meaning-only semantic accents. App code is MIT licensed; bundled fonts and design assets retain their notices in `App/Fonts/` and `App/PaglaDESIGN-LICENSE.txt`.

## Scope and permissions

- **Public Apple frameworks only:** Uses CoreGraphics, AppKit, SwiftUI, IOKit, AppIntents, and Accessibility (`AXUIElement`). External brightness control appears only when a monitor exposes a unique public DDC/CI bus (many Apple Silicon external paths do not expose public `IOFramebuffer` DDC/CI).
- **Explicit macOS permissions:** Window gathering/tiling and Control Center Screen Mirroring selection require Accessibility permission; Light/Dark appearance switching uses AppleEvents to `System Events`; Screen Sharing remains controlled by macOS System Settings.
- **No private telemetry:** All presets, profiles, and observations stay on your Mac.

## Contributing and security

- See [CONTRIBUTING.md](./CONTRIBUTING.md) for pull request guidelines and verification rules.
- See [SECURITY.md](./SECURITY.md) for trust boundaries and private vulnerability reporting.
- Never attach local diagnostic exports (`*-diagnostics.txt`), account names, serial numbers, or private IP addresses to issues or pull requests.

## Ecosystem Directory

| Repository | Role | Surface Link |
| :--- | :--- | :--- |
| **[PaglaDISPLAY](https://github.com/paglaai/PaglaDISPLAY)** | Native macOS Display & Layout Control Room | [Releases](https://github.com/paglaai/PaglaDISPLAY/releases) |
| **[PaglaSPACE](https://github.com/paglaai/PaglaSPACE)** | Sovereign Web Gateway & Showcase | [www.paglaai.space](https://www.paglaai.space) |
| **[PaglaDESIGN](https://github.com/paglaai/PaglaDESIGN)** | Canonical Design Authority & FastMCP | [paglaai.github.io/pagladesign](https://paglaai.github.io/pagladesign) |
| **[PaglaMLX](https://github.com/paglaai/PaglaMLX)** | Apple Silicon Local MLX Inference | [paglaai.space/products/paglamlx.html](https://www.paglaai.space/products/paglamlx.html) |
| **[PaglaHUB](https://github.com/paglaai/PaglaHUB)** | Local-First Filesystem & Knowledge Workstation | [PaglaHUB](https://github.com/paglaai/PaglaHUB) |
| **[PaglaGPT](https://github.com/paglaai/PaglaGPT)** | Sovereign AI Architect & Reasoner | [paglaai.space/products/paglagpt.html](https://www.paglaai.space/products/paglagpt.html) |
| **[PaglaROUTER](https://github.com/paglaai/PaglaROUTER)** | Fail-Closed LLM Load Balancer & Proxy | [paglaai.space/products/](https://www.paglaai.space/products/) |
| **[PaglaDOC](https://github.com/paglaai/PaglaDOC)** | Fern Documentation & OpenAPI Engine | [paglaai.docs.buildwithfern.com](https://paglaai.docs.buildwithfern.com) |
| **[PaglaEXTENSION](https://github.com/paglaai/PaglaEXTENSION)** | Ambient Browser Companion & Sidecar | [paglaai.space/products/](https://www.paglaai.space/products/) |
| **[B3K4R](https://github.com/paglaai/B3K4R)** | Autonomous Agent & Workflow Daemon | [paglaai.space/products/](https://www.paglaai.space/products/) |

## Communications & Inquiries

PaglaAI enforces strictly segmented, dedicated communication channels for operational integrity and privacy:

| Channel | Dedicated Address | Scope & Handling |
| :--- | :--- | :--- |
| **Technical & Product** | `info@paglaai.space` | General developer inquiries, runtime integration, and feedback. |
| **Legal & Compliance** | `legal@paglaai.space` | Licensing, terms of service, IP governance, and compliance. |
| **Security & Disclosure** | `security@paglaai.space` | Vulnerability disclosures, cryptographic review, and audit findings. |
| **Systems & Operations** | `ops@paglaai.space` | Edge infrastructure, routing availability, and deployment health. |
| **Parent Entity (AYNAGHOR)** | `PaglaAI@aynaghor.space` | Organizational leadership, ecosystem charter, and core directives. |
| **Executive Office** | `SecondSON@aynaghor.space` | Strategic architecture, sovereign identity, and high-altitude review. |
