# PaglaDISPLAY v0.4.1 Hardening, Refactoring, and Release Packaging Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver a security-hardened, modularized, privacy-scrubbed, and universally packaged `PaglaDISPLAY` v0.4.1 release with expanded unit test coverage and GitHub Release automation.

**Architecture:** Harden `/Users/Shared/PaglaDISPLAY` trust/symlink/Trash boundaries and `SystemControl` preference atomicity, remove legacy `isDell`/`HostPolicy`/`ownerMirrorPair` assumptions in favor of generic `Hardware?` protection, split `Controls.swift` and `AirPlayVNCService.swift` into focused modules (automatically compiled via `PBXFileSystemSynchronizedRootGroup`), and ship a Universal (`arm64` + `x86_64`) Release DMG script and SHA-pinned GitHub Release workflow.

**Tech Stack:** Swift 6.0, SwiftUI, AppKit, CoreGraphics, IOKit, ApplicationServices, AppIntents, ImageIO, Xcode 16+ (`macos-15` runner, macOS 14.0+ target), `hdiutil`, `codesign`, `notarytool`, GitHub Actions.

**Spec:** [`docs/superpowers/specs/2026-12-06-pagladisplay-v0.4.1-hardening-design.md`](../specs/2026-12-06-pagladisplay-v0.4.1-hardening-design.md)

## Global Constraints

- Platform floor: macOS 14.0+ (`MACOSX_DEPLOYMENT_TARGET = 14.0`), `SWIFT_VERSION = 6.0` (strict concurrency).
- Zero third-party runtime dependencies; public Apple frameworks only (no private CoreDisplay/SkyLight APIs).
- Keep `App/PaglaDISPLAY.entitlements` scoped solely to `com.apple.security.automation.apple-events = true` and `ENABLE_HARDENED_RUNTIME = YES` on Release.
- All file deletions in `SharedProfileStore.delete` must use `FileManager.default.trashItem(at:resultingItemURL:)` rather than `removeItem`.
- Preserve `PaglaDESIGN v2.2.1` visual tokens and typography (`App/PaglaDesign.swift`).
- Never leave live `xcodebuild test` mutating the developer's macOS Dark/Light appearance.
- Standard test command (must pass without signing certificates): `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test`.

## Review Focus

1. **Non-root symlinked intermediate parent directory on wallpaper paths** (e.g., `/tmp/untrusted-link/wall.png` where parent is a user symlink and leaf is a regular file): must be rejected by `SharedProfileStore.validateWallpaperImage(at:)`, while root-owned macOS system symlinks (`/var -> /private/var`, `/tmp -> /private/tmp`, `/etc -> /private/etc`) remain permitted (`FileManager.default.temporaryDirectory` works).
2. **Pre-existing untrusted `/Users/Shared/PaglaDISPLAY` root directory** (e.g., `0o777` or `0o775` before `accounts/` exists): `SharedProfileStore.save` must throw before creating `accounts/` inside it.
3. **Oversized or untrusted-permission shared account JSON on `load`**: `SharedProfileStore.load` must inspect `fstat` ownership/permissions on the opened `O_NOFOLLOW` descriptor and reject untrusted files *before* reading/decoding JSON bytes.
4. **LaunchAgent `stagedPlistPath` containing single quotes (`'`), spaces, or command-substitution text**: `SharedLaunchAgent.globalInstallInstructions(stagedPlistPath:)` must escape `'` as `'\''` inside single quotes.
5. **`SystemControl.applyAppearance(.light/.dark)` when Automation (`System Events`) fails or returns `-1743`**: must return `succeeded == false` without flipping `AppleInterfaceStyleSwitchesAutomatically` to `false`.

---

## File Structure

- **Security & Persistence:**
  - Modify: `App/DisplayRecovery.swift` (add `SafeFileIO.readDataIfTrusted(from:maxBytes:validateStat:)`)
  - Modify: `App/SharedProfiles.swift` (directory/read ordering, ancestor symlink check, `CGImageSourceCreateWithURL`, `trashItem` deletion, single-quote escaping, off-main-actor wallpaper pre-validation helper)
  - Modify: `App/Profile.swift` (reuse `SharedProfileStore.validateWallpaperPathSyntax`)
  - Modify: `App/SystemControl.swift` (injectable appearance runner/prefs, execute AppleScript before mutating `AppleInterfaceStyleSwitchesAutomatically`)
- **Legacy Cleanup & Modular Split:**
  - Modify: `App/DisplayService.swift` (remove `Display.isDell` and `HostPolicy`)
  - Modify: `App/DisplayTransaction.swift` (remove `ownerMirrorPair` and `loginTarget`; replace `protectDell: Bool` with `protected: Hardware? = nil`)
  - Modify: `App/StatusWidget.swift` (remove `"Samsung S25"` and `"Nautilus"` button/placeholders)
  - Modify: `App/DisplayIntents.swift` (remove `"Nautilus"` default and Siri phrase)
  - Modify: `App/Controls.swift` -> Split into `App/Controls.swift`, `App/Controls+Transactions.swift`, `App/Controls+Integration.swift`
  - Replace: `App/AirPlayVNCService.swift` -> Split into `App/AirPlayTargets.swift`, `App/VNCService.swift`, `App/AirPlayMirroringService.swift`
- **Tests:**
  - Modify: `Tests/SharedProfilesAndBlindStateTests.swift`, `Tests/ProfileTests.swift`, `Tests/RecoveryTests.swift`, `Tests/PortabilityTests.swift`, `Tests/WorkspaceAndRemoteTests.swift`, `Tests/AppearanceTests.swift`
  - Create: `Tests/BrightnessAndSystemTests.swift`
- **Versioning, Packaging, CI & Docs:**
  - Modify: `PaglaDISPLAY.xcodeproj/project.pbxproj`, `App/PaglaDesign.swift`, `.github/workflows/ci.yml`, `.gitignore`, `README.md`, `PROJECT_OVERVIEW.md`, `SECURITY.md`
  - Create: `scripts/build-dmg.sh`, `.github/workflows/release.yml`
  - Remove: `dist/PaglaDISPLAY-0.4.dmg`

---

### Task 1: Security & File-Safety Hardening (`SharedProfiles`, `Profile`, `DisplayRecovery`)

**Files:**
- Modify: `App/DisplayRecovery.swift:4-55`
- Modify: `App/SharedProfiles.swift:112-226, 388-458`
- Modify: `App/Profile.swift:43-63`
- Test: `Tests/SharedProfilesAndBlindStateTests.swift`
- Test: `Tests/PersistenceHardeningTests.swift`

**Interfaces:**
- Produces in `SafeFileIO`:
  `static func readData(from url: URL, maxBytes: Int, validateStat: (stat) throws -> Void) throws -> (data: Data, stat: stat)?`
- Produces in `SharedProfileStore`:
  `static func validateAncestorDirectories(of url: URL) throws`
  `static func validateWallpaperImage(at path: String) throws -> URL`
- Consumed by `Profile.validate()`: `SharedProfileStore.validateWallpaperPathSyntax(_:)`

- [ ] **Step 1: Write failing tests for all four `/Users/Shared` Review Focus cases and `Profile.validate` wallpaper extension**

Add tests to `Tests/SharedProfilesAndBlindStateTests.swift` and `Tests/PersistenceHardeningTests.swift`:
```swift
// In Tests/SharedProfilesAndBlindStateTests.swift:
func testSaveRejectsUntrustedPreExistingRootBeforeCreatingAccountsSubdir() throws {
    let temp = FileManager.default.temporaryDirectory.appending(path: "pagla-pre-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true, attributes: [.posixPermissions: NSNumber(value: 0o777)])
    let store = SharedProfileStore(rootDirectory: temp)
    let profile = SharedAccountProfile(username: "alice")
    XCTAssertThrowsError(try store.save(profile))
    XCTAssertFalse(FileManager.default.fileExists(atPath: store.accountsDirectory.path))
}

func testLoadRejectsGroupWritableBeforeDecodingInvalidOrOversizedPayload() throws {
    let temp = FileManager.default.temporaryDirectory.appending(path: "pagla-load-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: temp) }
    let store = SharedProfileStore(rootDirectory: temp)
    try store.save(SharedAccountProfile(username: "alice"))
    let url = try store.fileURL(for: "alice")
    try Data("not-json".utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o666)], ofItemAtPath: url.path)
    XCTAssertThrowsError(try store.load(username: "alice")) { error in
        XCTAssertTrue(error.localizedDescription.contains("writable"))
    }
}

func testValidateWallpaperImageRejectsUserSymlinkedParentDirectory() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: "pagla-parent-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: base) }
    let realDir = base.appending(path: "real", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    let imgURL = realDir.appending(path: "wall.png")
    try pngData.write(to: imgURL)
    let linkDir = base.appending(path: "linked-parent")
    try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)
    let viaLinkedParent = linkDir.appending(path: "wall.png")
    XCTAssertThrowsError(try SharedProfileStore.validateWallpaperImage(at: viaLinkedParent.path))
}

func testDeleteUsesTrashItemAndRemovesProfileFromStore() throws {
    let temp = FileManager.default.temporaryDirectory.appending(path: "pagla-del-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: temp) }
    let store = SharedProfileStore(rootDirectory: temp)
    try store.save(SharedAccountProfile(username: "alice"))
    try store.delete(username: "alice")
    XCTAssertNil(try store.load(username: "alice"))
}

func testGlobalInstallInstructionsEscapesSingleQuotes() {
    let cmd = SharedLaunchAgent.globalInstallInstructions(stagedPlistPath: "/tmp/it's $(bad)/a.plist")
    XCTAssertTrue(cmd.contains("/tmp/it'\\''s $(bad)/a.plist"))
}

// In Tests/PersistenceHardeningTests.swift:
func testProfileValidateRejectsNonImageWallpaperExtension() throws {
    var profile = Profile()
    profile.wallpaperPath = "/tmp/not-an-image.sh"
    XCTAssertThrowsError(try profile.validate())
}
```

- [ ] **Step 2: Run targeted tests to verify they fail**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO -only-testing:PaglaDISPLAYTests/SharedProfilesAndBlindStateTests -only-testing:PaglaDISPLAYTests/PersistenceHardeningTests test`
Expected: FAIL (new assertions fail against current code).

- [ ] **Step 3: Implement `SafeFileIO.readData(from:maxBytes:validateStat:)` in `App/DisplayRecovery.swift`**

Refactor `readDataAndStat(from:maxBytes:)` to delegate to `readData(from:maxBytes:validateStat:)` which opens with `O_RDONLY | O_NOFOLLOW`, calls `fstat`, checks `S_IFREG`, invokes `try validateStat(st)` **before** calling `readBoundedBytes`.

- [ ] **Step 4: Implement `SharedProfiles.swift` and `Profile.swift` hardening**

1. In `SharedProfileStore.save`: call `try verifySafeSharedDirectoriesIfPresent()` **before** `SafeFileIO.ensureSafeDirectory(rootDirectory, ...)` and `ensureSafeDirectory(accountsDirectory, ...)`, then call `try verifySafeSharedDirectoriesIfPresent()` after.
2. In `SharedProfileStore.load`: use `SafeFileIO.readData(from: url, maxBytes: Self.maxProfileBytes) { st in try Self.verifyTrustedOwnershipAndPermissions(stat: st, label: url.lastPathComponent) }`.
3. Add `SharedProfileStore.validateAncestorDirectories(of url: URL) throws`: iterate cumulative parent paths from `/` down to `url.deletingLastPathComponent().pathComponents` using `Darwin.lstat`. If a component is `S_IFLNK`, allow it **only** when `st.st_uid == 0` and `(st.st_mode & (S_IWGRP | S_IWOTH)) == 0` and the link path is a macOS root-owned system firmlink/symlink (`/var`, `/tmp`, `/etc`); reject all other symlinked ancestor directories.
4. In `SharedProfileStore.validateWallpaperImage(at:)`: call `validateAncestorDirectories(of: url)`, open with `O_RDONLY | O_NOFOLLOW`, verify `fstat` `S_IFREG`, `st.st_size <= Int64(maxWallpaperBytes)`, `(st.st_mode & S_IWOTH) == 0`, and validate image headers via `CGImageSourceCreateWithURL(url as CFURL, nil)` (or fd-backed `CGDataProvider` without loading 64 MB into heap `Data`).
5. In `SharedProfileStore.delete(username:)`: replace `try FileManager.default.removeItem(at: url)` with `try FileManager.default.trashItem(at: url, resultingItemURL: nil)`.
6. In `SharedLaunchAgent.globalInstallInstructions(stagedPlistPath:)`: escape `'` as `'\''` before wrapping `stagedPlistPath` in `'...'`.
7. In `Profile.validate()`: replace inline `wallpaperPath` checks with `try SharedProfileStore.validateWallpaperPathSyntax(wallpaperPath)`.

- [ ] **Step 5: Run targeted tests to verify they pass**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO -only-testing:PaglaDISPLAYTests/SharedProfilesAndBlindStateTests -only-testing:PaglaDISPLAYTests/PersistenceHardeningTests test`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add App/DisplayRecovery.swift App/SharedProfiles.swift App/Profile.swift Tests/SharedProfilesAndBlindStateTests.swift Tests/PersistenceHardeningTests.swift
git commit -m "security: harden SharedProfiles ordering, ancestor symlinks, Trash deletion, and quote escaping"
```

---

### Task 2: `SystemControl` Non-Mutating Appearance Fix & Pure Utility Tests

**Files:**
- Modify: `App/SystemControl.swift:28-127`
- Create: `Tests/BrightnessAndSystemTests.swift`

**Interfaces:**
- Produces in `SystemControl`:
  `struct AppearanceBackend: Sendable` (or static testable entrypoint `applyAppearance(_ preference: SystemAppearancePreference, runScript: (String) -> (errorNumber: Int, message: String)?, setAutoSwitch: (Bool) -> Void) -> SystemAppearanceResult`) with default live `NSAppleScript` + `CFPreferences` implementations.

- [ ] **Step 1: Write failing tests in `Tests/BrightnessAndSystemTests.swift`**

Cover:
1. `testApplyAppearanceDoesNotDisableAutoSwitchWhenAppleScriptDenied` — pass mock `runScript` returning `(-1743, "Not authorized")`, verify `result.succeeded == false`, `result.permissionDenied == true`, `setAutoSwitch` is **never** called.
2. `testApplyAppearanceLightAndDarkDisableAutoSwitchOnlyAfterAppleScriptSucceeds` — pass mock `runScript` returning `nil`, verify `result.succeeded == true` and `setAutoSwitch(false)` was called once.
3. `testBrightnessReadingRejectsTruncatedInvalidRangeAndCorruptChecksum` — verify `BrightnessReading(reply:)` boundaries (`max == 0`, `current > max`, valid 100%).
4. `testDisplayIntentsEnumMappings` — verify `AppearanceOption` -> `SystemAppearancePreference` and `WorkspaceSplitOption` -> `WorkspaceTileLayout`.

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO -only-testing:PaglaDISPLAYTests/BrightnessAndSystemTests test`
Expected: FAIL (missing `applyAppearance(_:runScript:setAutoSwitch:)` overload).

- [ ] **Step 3: Refactor `SystemControl.applyAppearance` in `App/SystemControl.swift`**

Implement the injectable `applyAppearance(_:runScript:setAutoSwitch:)` helper and have `applyAppearance(_ preference:)` call it with live `NSAppleScript` and `CFPreferencesSetAppValue`/`CFPreferencesAppSynchronize`. Ensure `.light`/`.dark` executes `runScript` **before** `setAutoSwitch(false)`.

- [ ] **Step 4: Run test to verify it passes**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO -only-testing:PaglaDISPLAYTests/BrightnessAndSystemTests test`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add App/SystemControl.swift Tests/BrightnessAndSystemTests.swift
git commit -m "fix: avoid mutating auto-appearance preference when System Events fails"
```

---

### Task 3: Scrub Personal Device Names & Generalize `Layout` (`isDell` Removal)

**Files:**
- Modify: `App/DisplayService.swift:44-55, 185-187`
- Modify: `App/DisplayTransaction.swift:24-188`
- Modify: `App/StatusWidget.swift:136-170, 206-245`
- Modify: `App/DisplayIntents.swift:93-114, 220-232`
- Modify: `Tests/ProfileTests.swift`
- Modify: `Tests/RecoveryTests.swift`
- Modify: `Tests/PortabilityTests.swift`
- Modify: `Tests/PersistenceHardeningTests.swift`
- Modify: `Tests/SharedProfilesAndBlindStateTests.swift`

**Interfaces:**
- Produces in `DisplayTransaction.swift`:
  `Layout.init(displays: [Display], selected: Hardware?, protected: Hardware? = nil) throws`
  `Layout.recommended(displays: [Display], protected: Hardware? = nil) throws -> Layout`
  (Removes `Display.isDell`, `HostPolicy`, `Layout.ownerMirrorPair`, `Layout.loginTarget`.)
- Produces in `DisplayIntents.swift`:
  `ConnectAirPlayTargetIntent` with `@Parameter(title: "Target Name")` (no hardcoded `"Nautilus"` default) and generic AppShortcut phrase `"Connect wireless display in \(.applicationName)"`.

- [ ] **Step 1: Update `ProfileTests.swift`, `RecoveryTests.swift`, `PortabilityTests.swift`, `PersistenceHardeningTests.swift`, and `SharedProfilesAndBlindStateTests.swift` to target the new generic `protected: Hardware?` API**

Replace `protectDell: false` -> omit or `protected: nil`, replace `protectDell: true` -> `protected: extHardware`, replace `isDell` assertions with hardware equality, and replace `loginTarget` tests in `ProfileTests.swift` with `Layout.recommended(displays:protected:)` + `headlessMirror` + `Layout.init(..., protected:)` tests.

- [ ] **Step 2: Run tests to verify compilation fails against old `DisplayService`/`DisplayTransaction` API**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO test`
Expected: FAIL to compile (`extra argument 'protected'`, `ownerMirrorPair` / `loginTarget` / `isDell` removed or unused).

- [ ] **Step 3: Implement generic `Hardware?` protection and personal string cleanup**

1. In `App/DisplayService.swift`: delete `Display.isDell` and `enum HostPolicy`.
2. In `App/DisplayTransaction.swift`:
   - Remove `ownerMirrorPair` and `loginTarget`.
   - Change `Layout.init(displays:selected:protected: Hardware? = nil)`: if `let protected`, verify `participating.first(where: { $0.hardware == protected && !$0.asleep })` exists (else throw `DisplayIssue("The protected display must be connected and awake before previewing a layout.")`) and use it as fallback `preferred` when `selected == nil`.
   - Change `Layout.recommended(displays:protected: Hardware? = nil)`: if `protected == nil`, return `try target(.preferred, displays: displays, mode: nil, previous: nil)`; otherwise verify `protected` exists in `displays` and `placements` (else throw `DisplayIssue("The protected display is unavailable.")`) and compute the safe primary/mirror layout around `protected` + `builtIn`.
3. In `App/StatusWidget.swift`: change `"VNC fallback (Samsung S25 & mobile)"` -> `"VNC fallback (Mobile & remote)"`, change Samsung body copy -> `"Connect from any mobile or desktop VNC viewer using the Tailscale or Local Network vnc:// address above."`, remove the `"Quick-add \"Nautilus\""` button, and change `"Nautilus"` placeholders to `"Living Room TV"`.
4. In `App/DisplayIntents.swift`: remove `default: "Nautilus"` on `ConnectAirPlayTargetIntent.targetName`, update description to `"Connects to a saved AirPlay or wireless display via Screen Mirroring."`, and update the AppShortcut phrase to `"Connect wireless display in \(.applicationName)"`.

- [ ] **Step 4: Run full unit test suite to verify all tests pass**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test`
Expected: TEST SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add App/DisplayService.swift App/DisplayTransaction.swift App/StatusWidget.swift App/DisplayIntents.swift Tests/
git commit -m "refactor: remove legacy isDell policy and personal device strings"
```

---

### Task 4: Split `Controls.swift` & `AirPlayVNCService.swift` + Remote/Intent Tests

**Files:**
- Modify: `App/Controls.swift`
- Create: `App/Controls+Transactions.swift`
- Create: `App/Controls+Integration.swift`
- Create: `App/AirPlayTargets.swift`
- Create: `App/VNCService.swift`
- Create: `App/AirPlayMirroringService.swift`
- Remove: `App/AirPlayVNCService.swift` (via `trashItem` / `git rm`)
- Modify: `Tests/WorkspaceAndRemoteTests.swift`

**Interfaces:**
- All existing public/internal symbol names (`Controls`, `AirPlayTarget`, `AirPlayTargetLibrary`, `AirPlayTargetStore`, `AirPlayConnectResult`, `VNCInterfaceKind`, `VNCEndpoint`, `VNCReadinessStatus`, `AirPlayVNCService`) remain unchanged so UI views and tests keep compiling seamlessly.

- [ ] **Step 1: Add loopback TCP probe & AirPlay/VNC error-path tests to `Tests/WorkspaceAndRemoteTests.swift`**

Add:
- `testIsPortListeningDetectsLoopbackListenerAndClosedPort`: bind an ephemeral `AF_INET`/`SOCK_STREAM` socket on `127.0.0.1:0`, `listen`, read assigned port via `getsockname`, assert `AirPlayVNCService.isPortListening(host: "127.0.0.1", port: port) == true`, close socket, assert `false`.
- `testAirPlayTargetLibraryRejectsControlCharsAndDuplicates` (strengthening coverage if needed).

- [ ] **Step 2: Run `WorkspaceAndRemoteTests` to verify baseline pass**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO -only-testing:PaglaDISPLAYTests/WorkspaceAndRemoteTests test`
Expected: PASS.

- [ ] **Step 3: Split `App/Controls.swift` into three focused files**

- `App/Controls.swift`: `Controls` properties, `init`, `start()`, `stop()`, `hotkey(_:)`, `update(_:)`, `editShortcut(_:)`, `finishRecording()`, `editPresets(_:)`, `Confirmation` view (keep under ~200 lines).
- `App/Controls+Transactions.swift`: `enforceHeadlessSafeMode()`, `prepareLoginLayout()`, `saveRecovery(_:)`, `protect(_:)`, `rememberCurrent()`, `recoveryPlan(_:)`, `preferredTarget(for:displays:)`, `unavailable(_:)`, `request(_:)`, `presetIssue(_:)`, `requestPreset(_:)`, `requestRecommendation()`, `requestMode(_:on:)`, `review(_:plan:)`, `beginPreview(_:_:title:)`, `presentConfirmation(deadline:screen:)`.
- `App/Controls+Integration.swift`: `importProfile()`, `exportProfile()`, `applySharedAccountProfile(automatic:)`, `saveSharedAccountProfile(_:verifyWallpaperOnDisk:)`, `deleteSharedAccountProfile(username:)`, `addAirPlayTarget(name:kind:notes:)`, `removeAirPlayTarget(id:)`, `connectAirPlayTarget(named:)`, `refreshVNCStatus()`.
- Change visibility of any cross-file private properties/methods used by extensions from `private` to `internal` (or `private(set)` where appropriate).

- [ ] **Step 4: Split `App/AirPlayVNCService.swift` into three focused files and trash the old file**

- `App/AirPlayTargets.swift`: `AirPlayTarget`, `AirPlayTargetLibrary`, `AirPlayTargetStore`, `AirPlayConnectResult`.
- `App/VNCService.swift`: `VNCInterfaceKind`, `VNCEndpoint`, `VNCReadinessStatus`, `enum AirPlayVNCService` (`defaultVNCPort`, `adminEnableScreenSharingCommand`, validation, IPv4 classification, `vncURL`, `activeIPv4Endpoints`, `isPortListening`, `probeVNCReadiness`, `openScreenSharingSettings`).
- `App/AirPlayMirroringService.swift`: `extension AirPlayVNCService` (`connectAirPlayTarget`, `pressMenuBarItem`, `findElement`, `elementMatches`).
- Untrack and route `App/AirPlayVNCService.swift` to macOS Trash (`git rm --cached App/AirPlayVNCService.swift` and move the file to Trash via Finder/`trashItem`).

- [ ] **Step 5: Run full unit test suite**

Run: `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test`
Expected: TEST SUCCEEDED (all Swift 6 files compile cleanly under `PBXFileSystemSynchronizedRootGroup` and all tests pass).

- [ ] **Step 6: Commit**

```bash
git add App/ Tests/WorkspaceAndRemoteTests.swift
git commit -m "refactor: split Controls and AirPlayVNCService into focused modules"
```

---

### Task 5: Versioning, Universal Release DMG Packaging, CI & Docs (`v0.4.1`)

**Files:**
- Modify: `PaglaDISPLAY.xcodeproj/project.pbxproj` (`MARKETING_VERSION` -> `0.4.1`, `CURRENT_PROJECT_VERSION` -> `6`)
- Modify: `App/PaglaDesign.swift:8` (fallback `"0.4.1"`)
- Create: `scripts/build-dmg.sh`
- Modify: `.github/workflows/ci.yml`
- Create: `.github/workflows/release.yml`
- Modify: `.gitignore` (replace `dist/*` + `!dist/PaglaDISPLAY-0.4.dmg` with `dist/`)
- Modify: `README.md`, `PROJECT_OVERVIEW.md`, `SECURITY.md`
- Remove: `dist/PaglaDISPLAY-0.4.dmg`

- [ ] **Step 1: Bump version metadata to `0.4.1` (build `6`)**

Update `MARKETING_VERSION` to `0.4.1` and `CURRENT_PROJECT_VERSION` to `6` in `PaglaDISPLAY.xcodeproj/project.pbxproj` (both app and test targets, Debug and Release), and update `App/PaglaDesign.swift` fallback to `"0.4.1"`.

- [ ] **Step 2: Create `scripts/build-dmg.sh` (`chmod +x`)**

Script behavior:
- Reads `MARKETING_VERSION` from `xcodebuild -showBuildSettings` (defaulting to `0.4.1`).
- Builds `PaglaDISPLAY` (`Release`, `ARCHS="arm64 x86_64"`, `ONLY_ACTIVE_ARCH=NO`, `CODE_SIGNING_ALLOWED=NO`) into a temporary `DerivedData` directory.
- Copies `PaglaDISPLAY.app` to staging, signs with `DEVELOPER_ID_APPLICATION` + `--options runtime --timestamp --entitlements App/PaglaDISPLAY.entitlements` if `$DEVELOPER_ID_APPLICATION` is non-empty, otherwise ad-hoc (`codesign --force --deep --sign - --entitlements App/PaglaDISPLAY.entitlements`).
- Runs `codesign --verify --deep --strict`.
- Stages `.app` + `ln -s /Applications` into a clean temp dir and builds `dist/PaglaDISPLAY-${VERSION}.dmg` using `hdiutil create -volname "PaglaDISPLAY" -srcfolder ... -ov -format UDZO -noanyowners`.
- Runs `hdiutil verify`.
- If `$DEVELOPER_ID_APPLICATION` and notary credentials (`$APPLE_NOTARY_KEYCHAIN_PROFILE` or `$APPLE_API_KEY_ID` + `$APPLE_API_ISSUER_ID` + `$APPLE_API_KEY_PATH`) are set, signs the DMG, submits via `xcrun notarytool submit --wait`, and runs `xcrun stapler staple`.
- Writes `dist/PaglaDISPLAY-${VERSION}.dmg.sha256` via `shasum -a 256`.

- [ ] **Step 3: Update `.github/workflows/ci.yml` and create `.github/workflows/release.yml`**

- In `.github/workflows/ci.yml`: keep `arm64` unit tests and add a `Universal Release Build` step (`xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -configuration Release -destination 'generic/platform=macOS' ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO build`).
- In `.github/workflows/release.yml`: follow `PaglaDESIGN`'s `release.yml` (`push.tags: ["v*"]`, `workflow_dispatch`, SHA-pinned `actions/checkout` and `softprops/action-gh-release`), run tests on `macos-15`, import optional `APPLE_CERTIFICATE_P12` / App Store Connect API key into a temporary keychain if secrets exist, run `scripts/build-dmg.sh`, and upload `dist/PaglaDISPLAY-*.dmg` and `.sha256` to GitHub Releases with `generate_release_notes: true`.

- [ ] **Step 4: Remove tracked `dist/PaglaDISPLAY-0.4.dmg` and update `.gitignore` + docs**

- `git rm --cached dist/PaglaDISPLAY-0.4.dmg` and move `dist/PaglaDISPLAY-0.4.dmg` to macOS Trash (avoiding hard unlinking).
- Update `.gitignore` to ignore `dist/`.
- Update `README.md`, `PROJECT_OVERVIEW.md`, and `SECURITY.md` to reference `0.4.1`, GitHub Releases + `scripts/build-dmg.sh`, and generic `"Living Room TV"` example instead of `"Nautilus"`.

- [ ] **Step 5: Run full verification (unit tests + Universal Release build + `scripts/build-dmg.sh` smoke test)**

Run:
1. `xcodebuild -project PaglaDISPLAY.xcodeproj -scheme PaglaDISPLAY -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build test`
2. `./scripts/build-dmg.sh`
3. `lipo -archs` on the built binary inside `dist/PaglaDISPLAY-0.4.1.dmg` (or staged `.app`) and `hdiutil verify dist/PaglaDISPLAY-0.4.1.dmg`
Expected: All unit tests PASS, Universal `arm64 x86_64` binary verified, `UDZO` DMG + `.sha256` verified.

- [ ] **Step 6: Commit**

```bash
git add PaglaDISPLAY.xcodeproj/project.pbxproj App/PaglaDesign.swift scripts/build-dmg.sh .github/workflows/ci.yml .github/workflows/release.yml .gitignore README.md PROJECT_OVERVIEW.md SECURITY.md
git commit -m "chore: package PaglaDISPLAY 0.4.1 Universal DMG and GitHub Release workflow"
```
