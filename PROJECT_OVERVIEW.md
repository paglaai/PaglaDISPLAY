# PaglaDISPLAY

PaglaDISPLAY is a native macOS menu bar utility for display inventory, saved layouts, and local troubleshooting. The app targets macOS 14 or later and supports Apple silicon and Intel builds.

## Design and architecture

The settings UI follows PaglaDESIGN v2.2.1. SwiftUI renders the settings and AppKit integrates with the menu bar, display services, and system settings. CoreGraphics provides display inventory and temporary layout configuration. IOKit is queried for monitor brightness only on explicit user request and only through a uniquely matched public display bus.

Presets, recovery layouts, and observations are stored locally for the signed-in account. Display previews validate device identities and advertised modes, capture a snapshot, verify the result, and request confirmation. A failed or expired preview triggers best-effort restoration.

## Safety boundaries

- Keep a usable display connected during a layout preview.
- Do not promise recovery from an operating-system hang, process exit, or disconnected screen.
- Treat login-item layouts as an explicit per-account preference.
- Do not modify login-window state, account security, another user's home, or private display APIs.
- Distinguish live observations from user reports and from unverified explanations.

## Verification

Use the Xcode scheme `PaglaDISPLAY` and the `PaglaDISPLAYTests` target. The automated display transaction tests use mocked display drivers. They do not establish that a hardware change or physical picture was verified on every Mac.
