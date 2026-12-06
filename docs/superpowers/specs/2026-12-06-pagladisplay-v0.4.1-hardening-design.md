# PaglaDISPLAY v0.4.1 Hardening, Refactoring, and Release Packaging Design

**Date:** 2026-12-06  
**Target Version:** `0.4.1` (build `6`)  
**Repository:** `paglaai/PaglaDISPLAY`  
**Status:** Approved (Ready for Implementation Plan)

---

## 1. Intent & Why

PaglaDISPLAY v0.4 shipped with strong foundational safety primitives (`SafeFileIO` with `O_NOFOLLOW`, bounded reads, mocked `DisplayTransaction` rollback, `BlindStateBaseline`), but an audit of the repository revealed four gaps before a clean public release:

1. **Trust-boundary ordering & safety gaps in `/Users/Shared/PaglaDISPLAY`**: `SharedProfileStore` creates directories before checking ownership, reads bytes before checking ownership/permissions, only checks leaf symlinks on wallpaper paths (not parent directories), loads up to 64 MB synchronously on `@MainActor`, leaves embedded single quotes unescaped in copyable `install` instructions, and calls `FileManager.default.removeItem` instead of macOS Trash (`trashItem`).
2. **State mutation on permission denial in `SystemControl`**: Switching to `.light` or `.dark` writes `AppleInterfaceStyleSwitchesAutomatically = false` to `CFPreferences` *before* running `NSAppleScript` against `System Events`, leaving Auto appearance disabled if Automation (`-1743`) is denied.
3. **Hardcoded personal hardware & device strings**: `Display.isDell` (`0x10ac`/`0xd054`), `HostPolicy.protectDell`, `Layout.ownerMirrorPair`/`loginTarget`, `"Samsung S25"` in `StatusWidget.swift`, and `"Nautilus"` defaults/shortcuts in `StatusWidget.swift` and `DisplayIntents.swift` leak personal machine assumptions into a public MIT utility.
4. **Release packaging & CI gaps**: `dist/PaglaDISPLAY-0.4.dmg` is a committed local ad-hoc snapshot, there is no reproducible Universal (`arm64` + `x86_64`) DMG build script or GitHub Release workflow, and `.github/workflows/ci.yml` only tests `arm64` Debug builds.

---

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
- Harden all `/Users/Shared/PaglaDISPLAY` file, directory, wallpaper, LaunchAgent, and deletion boundaries while preserving multi-admin (`current UID + root + admin-group`) trust.
- Prevent partial `CFPreferences` mutation when `System Events` Automation fails or is denied.
- Remove all personal device strings (`"Samsung S25"`, `"Nautilus"` defaults/buttons) and legacy `isDell` / `HostPolicy.protectDell` / `ownerMirrorPair` / `loginTarget` code; generalize protected display selection around `Hardware?`.
- Split oversized multi-concern files (`App/Controls.swift` and `App/AirPlayVNCService.swift`) into focused single-responsibility modules without breaking `PaglaDISPLAY.xcodeproj` (`PBXFileSystemSynchronizedRootGroup`).
- Expand mocked unit test coverage to cover all hardened/refactored paths plus previously untested pure logic (`BrightnessReading`, `SystemControl`, `DisplayIntents`, `AirPlayVNCService`, `SharedProfiles` hardening), and upgrade CI to verify both `arm64` tests and Universal `Release` builds.
- Add a reproducible Universal `Release` DMG script (`scripts/build-dmg.sh`) and tag-triggered GitHub Release workflow (`.github/workflows/release.yml`), and stop tracking binary `.dmg` artifacts in git.

### Non-Goals
- No new end-user features (such as virtual display creation, menu bar layout redesign, or Sparkle auto-updater) in `v0.4.1`.
- No private CoreDisplay/SkyLight APIs or expanded sandbox/entitlement surface (`App/PaglaDISPLAY.entitlements` keeps only `com.apple.security.automation.apple-events`).
- No mandatory hard-fail in `release.yml` when Developer ID / notarization secrets are absent (since no PaglaAI repo has Developer ID credentials configured yet).

### Anti-Goals
- Do not break local `xcodebuild ... build test` without signing certificates (`CODE_SIGNING_ALLOWED=NO`).
- Do not silently skip or weaken existing security/symlink/bounds assertions in `Tests/`.
- Do not alter `PaglaDESIGN v2.2.1` visual tokens, layout structure, or typography (`App/PaglaDesign.swift`).

---

## 3. Constraints

- **Platform & Toolchain**: macOS 14.0+ (`MACOSX_DEPLOYMENT_TARGET = 14.0`), Swift 6.0 (`SWIFT_VERSION = 6.0` strict concurrency), Xcode 16+ (`objectVersion = 71` with `PBXFileSystemSynchronizedRootGroup` for `App/` and `Tests/`).
- **Zero Third-Party Dependencies**: Pure Apple frameworks (`SwiftUI`, `AppKit`, `CoreGraphics`, `IOKit`, `ApplicationServices`, `AppIntents`, `ServiceManagement`, `OpenDirectory`, `ImageIO`, `UniformTypeIdentifiers`).
- **Safety Mandate**: All file deletions in `SharedProfileStore.delete` must route through `FileManager.default.trashItem(at:resultingItemURL:)`.
- **Ecosystem Alignment**:
  - Release DMG packaging follows [`PaglaHUB/scripts/build-dmg.sh`](../PaglaHUB/scripts/build-dmg.sh) and [`PaglaMLX/build_dmg.sh`](../PaglaMLX/build_dmg.sh) conventions (`hdiutil create ... -format UDZO -noanyowners` with `/Applications` symlink + `hdiutil verify`), extended for Universal `xcodebuild` Release archive/build + optional Developer ID & `notarytool` hooks.
  - GitHub Release workflow follows [`PaglaDESIGN/.github/workflows/release.yml`](../PaglaDESIGN/.github/workflows/release.yml) (`v*` tag + `workflow_dispatch`, SHA-pinned actions, `softprops/action-gh-release`).

---

## 4. Approaches Considered

### Approach A: Minimal Surgical Patch Only (Rejected)
Patch only the `SharedProfiles` ordering/quoting bugs, swap `"Samsung S25"` strings, add `scripts/build-dmg.sh`, and leave `isDell` / `HostPolicy.protectDell` / `Controls.swift` / `AirPlayVNCService.swift` untouched.
- **Trade-off**: Lowest immediate diff size, but leaves dead/confusing personal hardware (`0x10ac`/`0xd054`) and `loginTarget` branching inside `DisplayTransaction.swift`, leaves `Controls.swift` (`520` lines) and `AirPlayVNCService.swift` (`567` lines) monolithic, and leaves `SystemControl` partial mutation unfixed.

### Approach B: Full-Stack Hardening + Legacy Removal + Modular Split (Selected)
Execute the complete v0.4.1 cleanup: fix all security/state bugs, remove `isDell` / `HostPolicy.protectDell` / `ownerMirrorPair` / `loginTarget` in favor of generic `Hardware?` protection, split `Controls.swift` and `AirPlayVNCService.swift`, scrub personal device references, expand unit tests, and ship Universal Release DMG + GitHub Release automation.
- **Trade-off**: Touches more test fixtures (`ProfileTests`, `RecoveryTests`, `PortabilityTests`) and adds new Swift files in `App/`, so it requires careful verification of every call site and `swift 6` concurrency isolation, but results in a genuinely clean, auditable v0.4.1 baseline.

### Approach C: Developer-ID-Mandatory Release Pipeline (Rejected)
Require Apple Developer ID Application certificates and App Store Connect notarization keys in both local scripts and GitHub Actions.
- **Trade-off**: Blocks local and CI releases until Apple Developer Program credentials are imported (`security find-identity -v -p codesigning` currently reports `0 valid identities found` on this machine and no sibling PaglaAI repo stores signing secrets yet). Supporting optional Developer ID + `notarytool` hooks with ad-hoc fallback preserves readiness without blocking v0.4.1.

---

## 5. Decided Architecture & Design Details

### 5.1 Security & File-Safety Hardening

1. **`SharedProfileStore` (`App/SharedProfiles.swift`)**:
   - **Pre-creation directory trust check**: In `save(_:verifyWallpaperOnDisk:)`, call `try verifySafeSharedDirectoriesIfPresent()` **before** `try SafeFileIO.ensureSafeDirectory(...)`, then call `verifySafeSharedDirectoriesIfPresent()` again after directory creation. This prevents creating `accounts/` inside a root directory pre-created by an untrusted user.
   - **Stat-before-read ordering**: In `load(username:)`, inspect `lstat` (rejecting symlinks and non-regular files) and run `verifyTrustedOwnershipAndPermissions(stat:label:)` **before** reading bytes via `SafeFileIO`. (Optionally expose a helper in `SafeFileIO` or validate `fstat` inside an open-with-`O_NOFOLLOW` descriptor before reading, avoiding TOCTOU between `lstat` and `open`.)
   - **Symlinked parent directory & memory-bounded wallpaper validation**:
     - Keep `validateWallpaperPathSyntax(_:)` (checks leading `/`, <= 4096 UTF-8 bytes, no NUL/control chars, no `..`, valid image `UTType`).
     - In `validateWallpaperImage(at:)` (Builder-check call): walk each ancestor directory component of the path using `lstat` to reject any user-created or non-root symlinked parent directory, while permitting macOS root-owned system symlinks (`/var`, `/tmp`, `/etc` -> `/private/...`) so `FileManager.default.temporaryDirectory` and standard macOS system paths work cleanly without weakening user-space symlink defenses; keep `O_NOFOLLOW` on the leaf file, check `fstat` regular file, size `<= maxWallpaperBytes`, and `S_IWOTH == 0`.
     - Inspect image validity using `CGImageSourceCreateWithURL` (or `CGImageSourceCreateWithDataProvider` over a bounded file stream / off `@MainActor`) instead of reading up to 64 MB into heap `Data` synchronously on `@MainActor`.
     - Move `SharedProfileApplier.applyForCurrentUser` wallpaper validation off `@MainActor` (e.g. `Task.detached` or non-isolated validation helper) or ensure UI stays responsive, keeping the synchronous/async contract clean for `Controls` and tests.
   - **Shell quote escaping**: In `SharedLaunchAgent.globalInstallInstructions(stagedPlistPath:)`, POSIX single-quote escape `stagedPlistPath` (`replacingOccurrences(of: "'", with: "'\"'\"'")`) before wrapping in `'...'`.
   - **Trash deletion**: In `SharedProfileStore.delete(username:)`, after `lstat` symlink/regular-file and `verifyTrustedOwnershipAndPermissions` checks, delete via `try FileManager.default.trashItem(at: url, resultingItemURL: nil)` instead of `removeItem(at:)`.
   - **Profile wallpaper consistency (`App/Profile.swift`)**: Align `Profile.validate()`'s `wallpaperPath` check with `SharedProfileStore.validateWallpaperPathSyntax` (reusing a single shared validation helper so rules aren't duplicated).

2. **`SystemControl.applyAppearance` (`App/SystemControl.swift`)**:
   - In `.light` and `.dark` cases, execute `NSAppleScript` (`System Events`) **first** (or restore prior `AppleInterfaceStyleSwitchesAutomatically` if `NSAppleScript` fails). Executing `NSAppleScript` first avoids mutating `kCFPreferencesAnyApplication` when Automation permission (`-1743`) is denied; once AppleScript succeeds, write `AppleInterfaceStyleSwitchesAutomatically = false` and synchronize.

### 5.2 Privacy Polish & Legacy Cleanup

1. **Personal device string removal**:
   - `App/StatusWidget.swift`: Change `"VNC fallback (Samsung S25 & mobile)"` -> `"VNC fallback (Mobile & remote)"` (or `"VNC fallback"`), change `"Connect from Samsung S25 or any mobile VNC viewer..."` -> `"Connect from any mobile or desktop VNC viewer..."`, remove the `"Quick-add \"Nautilus\""` button, and replace `"e.g. Nautilus"` / `"(for example \"Nautilus\")"` with generic placeholders (e.g., `"e.g. Living Room TV"`).
   - `App/DisplayIntents.swift`: Update `ConnectAirPlayTargetIntent` description (`"Connects to a saved AirPlay or wireless display via Screen Mirroring."`), remove `default: "Nautilus"` on `@Parameter(title: "Target Name")` (or make it a non-personal prompt/parameter with no hardcoded personal device default), and replace the AppShortcut phrase `"Connect to Nautilus in \(.applicationName)"` with `"Connect wireless display in \(.applicationName)"` (or parameterized phrase supported by AppIntents).
   - `README.md` and `PROJECT_OVERVIEW.md`: Replace `Nautilus` examples with generic wording (e.g., `"Living Room TV"`).

2. **Remove `isDell` / `HostPolicy.protectDell` / `ownerMirrorPair` / `loginTarget`**:
   - `App/DisplayService.swift`: Remove `Display.isDell` and `enum HostPolicy`.
   - `App/DisplayTransaction.swift`:
     - Replace `Layout.init(displays: [Display], selected: Hardware?, protectDell: Bool = HostPolicy.protectDell)` with `Layout.init(displays: [Display], selected: Hardware?, protected: Hardware? = nil)`. When `protected` is non-nil, verify that exact `Hardware` exists in `participating`, is not asleep, and anchor/prefer it if `selected == nil` (throwing `"The protected display must be connected and awake before previewing a layout."` if missing or asleep).
     - Remove `ownerMirrorPair` and `loginTarget`.
     - Replace `Layout.recommended(displays: [Display], protectDell: Bool = HostPolicy.protectDell)` with `Layout.recommended(displays: [Display], protected: Hardware? = nil)`. When `protected` is nil, return `try target(.preferred, displays: displays, mode: nil, previous: nil)`. When `protected` is provided, verify it is present in `displays` and `placements` (throwing `"The protected display is unavailable."`), then preserve the existing primary/mirror topology safety logic around `protected` + `builtIn` (or delegate cleanly).
   - `App/Controls.swift` (and split files): Keep `protected: nil` when constructing `Layout` for interactive/login/recommendation actions (preserving standalone laptop previews and avoiding conflicts with `headlessSafeMode`), while continuing to enforce `recovery.protectedDisplay` consistently via `recovery.confirmationDesktop(for:displays:)` before applying or previewing changes. Keep `Layout(..., protected:)` and `Layout.recommended(displays:protected:)` for explicit programmatic callers and unit tests.

### 5.3 Modularizing `Controls.swift` and `AirPlayVNCService.swift`

- **`Controls.swift` (`520` lines) split**:
  - `App/Controls.swift`: Core `@MainActor final class Controls` stored properties, `init`, `start()`, `stop()`, hotkey handling, `update(_:)`, and `Confirmation` view (or move `Confirmation` into its own small view file/extension).
  - `App/Controls+Transactions.swift` (or `ControlsLayoutCoordinator.swift`): `enforceHeadlessSafeMode()`, `prepareLoginLayout()`, `protect(_:)`, `rememberCurrent()`, `recoveryPlan(_:)`, `unavailable(_:)`, `request(_:)`, `presetIssue(_:)`, `requestPreset(_:)`, `requestRecommendation()`, `requestMode(_:on:)`, `review(_:plan:)`, `beginPreview(_:_:title:)`, `presentConfirmation(deadline:screen:)`.
  - `App/Controls+Integration.swift` (or `ControlsAccountsAndRemote.swift`): `importProfile()`, `exportProfile()`, `applySharedAccountProfile(automatic:)`, `saveSharedAccountProfile(_:verifyWallpaperOnDisk:)`, `deleteSharedAccountProfile(username:)`, `addAirPlayTarget(...)`, `removeAirPlayTarget(id:)`, `connectAirPlayTarget(named:)`, `refreshVNCStatus()`.
- **`AirPlayVNCService.swift` (`567` lines) split**:
  - `App/AirPlayTargets.swift`: `AirPlayTarget`, `AirPlayTargetLibrary`, `AirPlayTargetStore`, `AirPlayConnectResult`.
  - `App/VNCService.swift`: `VNCInterfaceKind`, `VNCEndpoint`, `VNCReadinessStatus`, and `AirPlayVNCService` VNC/network validation & TCP readiness probing (`validatePort`, `isValidIPv4`, `validateHost`, `classifyIPv4`, `vncURL`, `activeIPv4Endpoints`, `isPortListening`, `probeVNCReadiness`, `openScreenSharingSettings`, `adminEnableScreenSharingCommand`).
  - `App/AirPlayMirroringService.swift`: `extension AirPlayVNCService` containing Accessibility-based Control Center Screen Mirroring selection (`connectAirPlayTarget`, `pressMenuBarItem`, `findElement`, `elementMatches`).

### 5.4 Expanded Unit Tests & CI Pipeline

- **Update existing tests for generic `Hardware?` protection**:
  - `Tests/ProfileTests.swift`, `Tests/RecoveryTests.swift`, `Tests/PortabilityTests.swift`: Replace `isDell` / `protectDell` / `loginTarget` test cases with generic `protected: Hardware?` protection, `Layout.recommended(displays:protected:)`, and `Layout.headlessMirror(displays:)` coverage.
- **New/expanded unit tests**:
  - `Tests/SharedProfilesAndBlindStateTests.swift` (or dedicated `Tests/SharedProfilesHardeningTests.swift`):
    - Pre-existing untrusted parent directory rejection in `SharedProfileStore.save`.
    - Untrusted ownership/permissions rejected before decoding/trusting in `load`.
    - Symlinked parent directory rejection in `validateWallpaperImage(at:)`.
    - `SharedLaunchAgent.globalInstallInstructions` single-quote escaping.
    - `SharedProfileStore.delete` Trash routing (verifying file disappears from `accounts/` and moves to Trash without leaving symlink/untrusted gaps).
  - `Tests/BrightnessAndSystemTests.swift`:
    - `BrightnessReading(reply:)` valid VCP reply parsing, checksum verification, max==0 / current>max / bad-header rejections.
    - `SystemAppearancePreference` titles, `DisplayIntents` `AppearanceOption` / `WorkspaceSplitOption` mappings, `ConnectAirPlayTargetIntent` parameter validation, and `SystemControl` non-mutating error behavior when `applyAppearance` fails (mocked/verified where possible without mutating live user appearance during CI).
  - `Tests/WorkspaceAndRemoteTests.swift`:
    - Loopback socket probe (`AirPlayVNCService.isPortListening`) using an ephemeral local `Darwin.socket` listener on `127.0.0.1` + closed-port negative test.
    - `Profile.validate()` wallpaper path consistency (rejects non-image extension / traversal / control chars).
- **CI updates (`.github/workflows/ci.yml`)**:
  - Keep `arm64` unit test run (`xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test`).
  - Add Universal (`ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO`) `Release` build verification step (`CODE_SIGNING_ALLOWED=NO`) to guarantee Intel + Apple Silicon compilation and Swift 6 concurrency cleanliness.

### 5.5 Release Packaging, Versioning & GitHub Releases (`v0.4.1`)

- **Versioning**:
  - Update `MARKETING_VERSION` from `0.4` -> `0.4.1` and `CURRENT_PROJECT_VERSION` from `5` -> `6` across all target configurations (`Debug`, `Release`, `PaglaDISPLAY`, `PaglaDISPLAYTests`) in `PaglaDISPLAY.xcodeproj/project.pbxproj`.
  - Update `PaglaDesign.appVersion` fallback string in `App/PaglaDesign.swift` to `"0.4.1"`.
  - Update `README.md` version badge (`0.4.1`) and `SECURITY.md` supported version (`0.4.x`).
- **DMG Build Script (`scripts/build-dmg.sh`)**:
  - Builds `PaglaDISPLAY` (`Release`, `ARCHS="arm64 x86_64"`, `ONLY_ACTIVE_ARCH=NO`) into a temporary derived-data / archive output directory.
  - Signing mode:
    - If `DEVELOPER_ID_APPLICATION` is set (and exists in keychain), deep-signs `.app` with `--options runtime --timestamp --entitlements App/PaglaDISPLAY.entitlements --sign "$DEVELOPER_ID_APPLICATION"`.
    - Otherwise, falls back to ad-hoc signing (`codesign --force --deep --sign - --entitlements App/PaglaDISPLAY.entitlements`).
  - Verifies signature (`codesign --verify --deep --strict`).
  - Stages `PaglaDISPLAY.app` + `ln -s /Applications` into a clean temp dir and creates `dist/PaglaDISPLAY-<version>.dmg` via `hdiutil create -volname "PaglaDISPLAY" -srcfolder ... -ov -format UDZO -noanyowners`.
  - Runs `hdiutil verify`.
  - If `APPLE_NOTARY_KEYCHAIN_PROFILE` (or App Store Connect API key env vars `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_KEY_PATH`) and `DEVELOPER_ID_APPLICATION` are configured, submits the DMG via `xcrun notarytool submit --wait` and staples via `xcrun stapler staple` (also supports signing the DMG itself if Developer ID is active).
  - Emits `dist/PaglaDISPLAY-<version>.dmg.sha256`.
- **GitHub Release Workflow (`.github/workflows/release.yml`)**:
  - Follows `PaglaDESIGN` pattern: triggered on `push.tags: ["v*"]` and `workflow_dispatch` (with `tag` input).
  - Uses SHA-pinned GitHub Actions (`actions/checkout`, `softprops/action-gh-release`).
  - Runs on `macos-15`, runs full unit tests, optionally imports Developer ID certificate & App Store Connect API key if repository secrets (`APPLE_CERTIFICATE_P12`, `APPLE_CERTIFICATE_PASSWORD`, `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_KEY_P8`, `DEVELOPER_ID_APPLICATION`) are provided, runs `scripts/build-dmg.sh`, and uploads `PaglaDISPLAY-<version>.dmg` + `.sha256` to GitHub Releases with `generate_release_notes: true`.
- **Stop tracking binary DMGs in git**:
  - Remove `dist/PaglaDISPLAY-0.4.dmg` from git (`git rm` / trash local snapshot) and simplify `.gitignore` to `dist/` so build outputs are never tracked in git.
  - Update `README.md` and `SECURITY.md` to point users to GitHub Releases instead of `dist/PaglaDISPLAY-0.4.dmg`.

---

## 6. Left to the Builder

- Exact helper method factoring within the split `Controls+*.swift` and `AirPlay*` / `VNCService` files.
- Exact SHA-1 commit hashes for pinned GitHub Actions (`actions/checkout@v4`, `softprops/action-gh-release@v2`) in `.github/workflows/release.yml` (verify current upstream SHAs at implementation time).
- Exact test method names and mock/loopback socket setup details in `Tests/`.
- Ensuring `SystemControl` tests never mutate the developer's live macOS Dark/Light appearance during `xcodebuild test`.
