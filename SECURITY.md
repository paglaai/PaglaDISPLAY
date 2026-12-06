# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| 0.4.1 (`0.4.x`, `main`) | Yes |
| < 0.4.1 | No |

## Reporting a Vulnerability

Please do **not** open a public GitHub issue for security vulnerabilities, privilege-boundary bugs, or symlink/file-handling flaws.

Instead, report vulnerabilities privately through [GitHub Security Advisories](https://github.com/paglaai/PaglaDISPLAY/security/advisories/new). Include:

- A description of the affected component and trust boundary
- Steps to reproduce or a minimal proof of concept
- Any relevant macOS version or entitlement context (with personal usernames, serial numbers, and private IPs redacted)

## Security Architecture & Boundaries

- **Public Apple frameworks only:** PaglaDISPLAY uses CoreGraphics, AppKit, SwiftUI, IOKit, AppIntents, and Accessibility (`AXUIElement`) APIs without private display frameworks.
- **Explicit user permissions:** Accessibility, AppleEvents/System Events (scoped via `App/PaglaDISPLAY.entitlements` under Hardened Runtime), and Screen Sharing controls are gated on explicit macOS user authorization and degrade gracefully when denied.
- **Hardened file I/O:** Persisted profiles, presets, and shared account configs enforce bounded file sizes, `O_NOFOLLOW` symlink rejection, UID/permission checks on shared directories and files, and strict JSON schema validation without executing shell scripts from stored configuration.
- **Release packaging:** Release builds enable `ENABLE_HARDENED_RUNTIME = YES`. Official `0.4.1` Universal disk images and `.sha256` checksums are published on [GitHub Releases](https://github.com/paglaai/PaglaDISPLAY/releases); build and verify local Universal Release `.dmg` installers from source using `./scripts/build-dmg.sh` (ad-hoc signed by default, or Developer ID signed and notarized when signing credentials are supplied).
- **No telemetry or cloud upload:** All display state, presets, and troubleshooting exports remain local to your Mac. Never share `*-diagnostics.txt` exports in public issues.
