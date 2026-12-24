import CoreGraphics
import Foundation
import ServiceManagement
import XCTest
@testable import PaglaDISPLAY

final class HeadlessSafetyAndDiagnosticsTests: XCTestCase {
    private let builtInHW = Hardware(vendor: 0x0610, model: 0x0001, serial: 0, uuid: "fixture-builtin-0001")
    private let externalHW = Hardware(vendor: 0x1e6d, model: 0x5b00, serial: 1001, uuid: "fixture-external-1001")
    private let secondaryExternalHW = Hardware(vendor: 0x4c2d, model: 0x2200, serial: 2002, uuid: "fixture-external-2002")

    private let retinaBuiltInMode = Mode(id: 1, width: 1440, height: 900, pixelsWide: 2880, pixelsHigh: 1800, hz: 60)
    private let native1080p60 = Mode(id: 10, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)
    private let native1080p50 = Mode(id: 11, width: 1920, height: 1080, pixelsWide: 1920, pixelsHigh: 1080, hz: 50)
    private let scaled900p60 = Mode(id: 12, width: 1600, height: 900, pixelsWide: 1600, pixelsHigh: 900, hz: 60)
    private let mirror16x10Mode = Mode(id: 13, width: 1440, height: 900, pixelsWide: 1440, pixelsHigh: 900, hz: 60)
    private let scaled1080pHiDPI = Mode(id: 14, width: 960, height: 540, pixelsWide: 1920, pixelsHigh: 1080, hz: 60)

    private func makeBuiltIn(
        id: CGDirectDisplayID = 1,
        active: Bool = true,
        primary: Bool = true,
        mirrored: Bool = false,
        mirrorSource: CGDirectDisplayID = 0,
        origin: CGPoint = .zero,
        asleep: Bool = false
    ) -> Display {
        Display(
            id: id,
            hardware: builtInHW,
            name: "Built-in Fixture",
            builtIn: true,
            active: active,
            primary: primary,
            mirrored: mirrored,
            mirrorSource: mirrorSource,
            origin: origin,
            mode: retinaBuiltInMode,
            modes: [retinaBuiltInMode],
            asleep: asleep
        )
    }

    private func makeExternal(
        id: CGDirectDisplayID = 20,
        hardware: Hardware? = nil,
        name: String = "External 1080p Fixture",
        active: Bool = true,
        primary: Bool = false,
        mirrored: Bool = false,
        mirrorSource: CGDirectDisplayID = 0,
        origin: CGPoint = CGPoint(x: 1440, y: 0),
        mode: Mode? = nil,
        modes: [Mode]? = nil,
        asleep: Bool = false
    ) -> Display {
        let allModes = modes ?? [native1080p60, native1080p50, scaled900p60, mirror16x10Mode]
        return Display(
            id: id,
            hardware: hardware ?? externalHW,
            name: name,
            builtIn: false,
            active: active,
            primary: primary,
            mirrored: mirrored,
            mirrorSource: mirrorSource,
            origin: origin,
            mode: mode ?? native1080p60,
            modes: allModes,
            asleep: asleep
        )
    }

    // MARK: - P0.1: Layout.recommended with unusable built-in / headless safe mode

    func testRecommendedPromotesExternalWhenBuiltInMarkedUnusable() throws {
        let builtIn = makeBuiltIn(active: true, primary: true)
        let ext = makeExternal(active: true, primary: false, origin: CGPoint(x: 1440, y: 0))
        let displays = [builtIn, ext]

        // Even when protected points to built-in, builtInMarkedUnusable must promote external.
        let beforeWithProtected = try Layout(displays: displays, selected: nil, protected: builtInHW)
        let recWithProtected = try beforeWithProtected.recommended(
            displays: displays,
            protected: builtInHW,
            builtInMarkedUnusable: true
        )
        XCTAssertEqual(recWithProtected.placements.first(where: { $0.hardware == externalHW })?.origin, .zero)
        XCTAssertNil(recWithProtected.placements.first(where: { $0.hardware == externalHW })?.mirror)
        XCTAssertEqual(recWithProtected.placements.first(where: { $0.hardware == builtInHW })?.mirror, externalHW)

        // With protected == nil and builtInMarkedUnusable == true, external becomes primary and built-in mirrors it.
        let before = try Layout(displays: displays, selected: nil)
        let rec = try before.recommended(displays: displays, builtInMarkedUnusable: true)
        XCTAssertEqual(rec.placements.first(where: { $0.hardware == externalHW })?.origin, .zero)
        XCTAssertNil(rec.placements.first(where: { $0.hardware == externalHW })?.mirror)
        XCTAssertEqual(rec.placements.first(where: { $0.hardware == builtInHW })?.mirror, externalHW)
    }

    func testRecommendedPromotesExternalWhenHeadlessSafeModeEnabled() throws {
        let builtIn = makeBuiltIn(active: true, primary: true, mirrored: true, mirrorSource: 0)
        let ext = makeExternal(active: false, primary: false, mirrored: true, mirrorSource: 1, origin: .zero, mode: mirror16x10Mode)
        let displays = [builtIn, ext]
        let before = try Layout(displays: displays, selected: nil)

        let rec = try before.recommended(displays: displays, headlessSafeMode: true)
        XCTAssertEqual(rec.placements.first(where: { $0.hardware == externalHW })?.origin, .zero)
        XCTAssertNil(rec.placements.first(where: { $0.hardware == externalHW })?.mirror)
        XCTAssertEqual(rec.placements.first(where: { $0.hardware == builtInHW })?.mirror, externalHW)
    }

    func testRecommendedWithUnusableBuiltInStillHandlesNoExternalDisplay() throws {
        let builtIn = makeBuiltIn(active: true, primary: true)
        let before = try Layout(displays: [builtIn], selected: nil)
        let rec = try before.recommended(displays: [builtIn], builtInMarkedUnusable: true)
        XCTAssertTrue(rec.matches(before))
    }

    // MARK: - P0.2: Layout.headlessMirror native mode selection & pinned mode override

    func testPreferredExternalModeChoosesNative1to1HighestPixelAndRefresh() {
        let virtual4KHiDPI75 = Mode(id: 47, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 75)
        let virtual4KHiDPI60 = Mode(id: 48, width: 1920, height: 1080, pixelsWide: 3840, pixelsHigh: 2160, hz: 60)
        let ext = makeExternal(
            mode: mirror16x10Mode,
            modes: [mirror16x10Mode, scaled900p60, native1080p50, scaled1080pHiDPI, virtual4KHiDPI75, virtual4KHiDPI60, native1080p60]
        )
        // Must pick true native 1:1 1920x1080@60Hz over virtual HiDPI 3840x2160@75Hz.
        XCTAssertEqual(Layout.preferredExternalMode(for: ext), native1080p60)
    }

    func testHeadlessMirrorUpgradesMismatchedMirrorModeToNative1080p() throws {
        let builtIn = makeBuiltIn(active: true, primary: true, mirrored: true, mirrorSource: 0)
        let ext = makeExternal(
            active: false,
            primary: false,
            mirrored: true,
            mirrorSource: 1,
            origin: .zero,
            mode: mirror16x10Mode,
            modes: [mirror16x10Mode, scaled900p60, native1080p50, native1080p60]
        )
        let desired = try XCTUnwrap(Layout.headlessMirror(displays: [builtIn, ext]))
        let extPlacement = try XCTUnwrap(desired.placements.first(where: { $0.hardware == externalHW }))
        XCTAssertNil(extPlacement.mirror)
        XCTAssertEqual(extPlacement.origin, .zero)
        XCTAssertEqual(extPlacement.mode, native1080p60)
        XCTAssertEqual(desired.placements.first(where: { $0.hardware == builtInHW })?.mirror, externalHW)
    }

    func testHeadlessMirrorFixesAlreadyExternalPrimaryWhenNonNativeModeActive() throws {
        let builtIn = makeBuiltIn(active: false, primary: false, mirrored: true, mirrorSource: 20, origin: .zero)
        let ext = makeExternal(
            active: true,
            primary: true,
            mirrored: true,
            mirrorSource: 0,
            origin: .zero,
            mode: scaled900p60,
            modes: [scaled900p60, native1080p60]
        )
        let desired = try XCTUnwrap(Layout.headlessMirror(displays: [builtIn, ext]))
        XCTAssertEqual(desired.placements.first(where: { $0.hardware == externalHW })?.mode, native1080p60)
    }

    func testHeadlessMirrorHonorsPinnedPreferredModeWhenAdvertised() throws {
        let builtIn = makeBuiltIn(active: true, primary: true)
        let ext = makeExternal(
            active: true,
            primary: false,
            mode: mirror16x10Mode,
            modes: [mirror16x10Mode, scaled900p60, native1080p60]
        )
        let desired = try XCTUnwrap(Layout.headlessMirror(
            displays: [builtIn, ext],
            preferredDisplay: externalHW,
            preferredMode: scaled900p60
        ))
        XCTAssertEqual(desired.placements.first(where: { $0.hardware == externalHW })?.mode, scaled900p60)

        // If pinned mode belongs to a different display, fall back to native 1080p60.
        let otherPinned = try XCTUnwrap(Layout.headlessMirror(
            displays: [builtIn, ext],
            preferredDisplay: secondaryExternalHW,
            preferredMode: scaled900p60
        ))
        XCTAssertEqual(otherPinned.placements.first(where: { $0.hardware == externalHW })?.mode, native1080p60)

        // If pinned mode is not advertised, fall back to native 1080p60.
        let unadvertised = Mode(id: 99, width: 2560, height: 1440, pixelsWide: 2560, pixelsHigh: 1440, hz: 60)
        let fallback = try XCTUnwrap(Layout.headlessMirror(
            displays: [builtIn, ext],
            preferredDisplay: externalHW,
            preferredMode: unadvertised
        ))
        XCTAssertEqual(fallback.placements.first(where: { $0.hardware == externalHW })?.mode, native1080p60)
    }

    // MARK: - P0.3: enforceHeadlessSafeMode drift detection & anti-thrash guard

    @MainActor
    func testEnforceHeadlessSafeModeDetectsMirrorDirectionDriftWithSameHardwareSet() throws {
        let now = ContinuousClock.now
        var state = [
            makeBuiltIn(active: true, primary: true, mirrored: false, mirrorSource: 0, origin: .zero),
            makeExternal(active: true, primary: false, mirrored: false, mirrorSource: 0, origin: CGPoint(x: 1440, y: 0), mode: mirror16x10Mode)
        ]
        var applyCount = 0
        let controls = Controls(monitor: Monitor(read: { state }))
        controls.headlessSafeMode = true

        let applyLayout: @MainActor (Layout, Layout) throws -> Void = { desired, _ in
            applyCount += 1
            state = state.map { display in
                let p = desired.placements.first(where: { $0.hardware == display.hardware })!
                let sourceID = p.mirror.flatMap { hw in state.first(where: { $0.hardware == hw })?.id } ?? 0
                return Display(
                    id: display.id,
                    hardware: display.hardware,
                    name: display.name,
                    builtIn: display.builtIn,
                    active: p.mirror == nil,
                    primary: p.origin == .zero && p.mirror == nil,
                    mirrored: desired.placements.contains(where: { $0.mirror != nil }),
                    mirrorSource: sourceID,
                    origin: p.origin,
                    mode: p.mode,
                    modes: display.modes,
                    asleep: display.asleep
                )
            }
        }

        // First call fixes extended layout -> external primary + native 1080p.
        controls.enforceHeadlessSafeMode(
            inventory: { state },
            apply: applyLayout,
            foregroundCheck: { true },
            now: { now }
        )
        XCTAssertEqual(applyCount, 1)
        XCTAssertTrue(state.first(where: { $0.hardware == externalHW })?.primary == true)
        XCTAssertEqual(state.first(where: { $0.hardware == externalHW })?.mode, native1080p60)

        // Second call with identical safe topology is a no-op.
        controls.enforceHeadlessSafeMode(
            inventory: { state },
            apply: applyLayout,
            foregroundCheck: { true },
            now: { now }
        )
        XCTAssertEqual(applyCount, 1)

        // Simulate macOS flipping mirror direction BACK to dead built-in with the EXACT SAME hardware set.
        state = [
            makeBuiltIn(active: true, primary: true, mirrored: true, mirrorSource: 0, origin: .zero),
            makeExternal(active: false, primary: false, mirrored: true, mirrorSource: 1, origin: .zero, mode: mirror16x10Mode)
        ]
        controls.enforceHeadlessSafeMode(
            inventory: { state },
            apply: applyLayout,
            foregroundCheck: { true },
            now: { now }
        )
        XCTAssertEqual(applyCount, 2, "Must re-enforce when mirror direction drifts even with identical hardware set")
        XCTAssertTrue(state.first(where: { $0.hardware == externalHW })?.primary == true)
        XCTAssertEqual(state.first(where: { $0.hardware == builtInHW })?.mirrorSource, 20)
    }

    @MainActor
    func testEnforceHeadlessSafeModeAntiThrashStopsAfterMaxFailures() {
        var now = ContinuousClock.now
        let state = [
            makeBuiltIn(active: true, primary: true),
            makeExternal(active: true, primary: false, origin: CGPoint(x: 1440, y: 0), mode: mirror16x10Mode)
        ]
        var attempts = 0
        let controls = Controls(monitor: Monitor(read: { state }))
        controls.headlessSafeMode = true

        let failingApply: @MainActor (Layout, Layout) throws -> Void = { _, _ in
            attempts += 1
            throw DisplayIssue("Mocked Quartz rejection")
        }

        // Advance clock generously between calls so backoff wouldn't block — maxRetries still halts looping.
        for _ in 0..<8 {
            controls.enforceHeadlessSafeMode(
                inventory: { state },
                apply: failingApply,
                foregroundCheck: { true },
                now: { now }
            )
            now = now.advanced(by: .seconds(120))
        }

        XCTAssertEqual(attempts, HeadlessSafeState.maxFailuresPerSignature)
    }

    // MARK: - P0.4: protectedDisplay conflict detection

    func testProtectedDisplayConflictDetection() {
        let builtIn = makeBuiltIn(active: true, primary: true)
        let ext = makeExternal(active: true, primary: false)
        let recovery = RecoveryState(protectedDisplay: builtInHW)

        // When built-in is NOT marked unusable -> no conflict.
        XCTAssertNil(recovery.protectedDisplayConflict(in: [builtIn, ext], builtInMarkedUnusable: false))

        // When built-in IS marked unusable and external is awake -> conflict suggesting external.
        let conflict = recovery.protectedDisplayConflict(in: [builtIn, ext], builtInMarkedUnusable: true)
        XCTAssertNotNil(conflict)
        XCTAssertEqual(conflict?.protectedHardware, builtInHW)
        XCTAssertEqual(conflict?.suggestedExternal?.hardware, externalHW)

        // When built-in IS marked unusable and no external is awake -> conflict with nil suggestedExternal.
        let soloConflict = recovery.protectedDisplayConflict(in: [builtIn], builtInMarkedUnusable: true)
        XCTAssertNotNil(soloConflict)
        XCTAssertNil(soloConflict?.suggestedExternal)

        // When protectedDisplay already points to external -> no conflict.
        let extRecovery = RecoveryState(protectedDisplay: externalHW)
        XCTAssertNil(extRecovery.protectedDisplayConflict(in: [builtIn, ext], builtInMarkedUnusable: true))
    }

    // MARK: - P0.5: Legacy UserDefaults preference key migration

    @MainActor
    func testLegacyLoginLayoutPreferenceMigrationUsesIsolatedSuite() {
        let suiteName = "space.paglaai.PaglaDISPLAY.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Neither key set -> no migration.
        XCTAssertNil(LoginLayout.migrateLegacyPreferenceIfNeeded(defaults: defaults))
        XCTAssertNil(defaults.object(forKey: LoginLayout.preferenceKey))

        // Legacy key set to true while new key unset -> migrates once.
        defaults.set(true, forKey: LoginLayout.legacyPreferenceKey)
        let note = LoginLayout.migrateLegacyPreferenceIfNeeded(defaults: defaults)
        XCTAssertNotNil(note)
        XCTAssertEqual(defaults.object(forKey: LoginLayout.preferenceKey) as? Bool, true)

        // Subsequent calls are no-ops.
        XCTAssertNil(LoginLayout.migrateLegacyPreferenceIfNeeded(defaults: defaults))

        // If new key is explicitly false while legacy is true, never overwrite user's choice.
        defaults.set(false, forKey: LoginLayout.preferenceKey)
        XCTAssertNil(LoginLayout.migrateLegacyPreferenceIfNeeded(defaults: defaults))
        XCTAssertEqual(defaults.object(forKey: LoginLayout.preferenceKey) as? Bool, false)
    }

    // MARK: - P1.6: Duplicate LaunchAgent & BTM approval reporting

    func testLaunchAgentAuditDetectsDuplicatesAndRequiresApproval() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pagla-la-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let globalURL = dir.appending(path: "global.plist")
        let userURL = dir.appending(path: "user.plist")
        try Data("<plist/>".utf8).write(to: globalURL)
        try Data("<plist/>".utf8).write(to: userURL)

        let both = SharedLaunchAgent.audit(
            globalPlistURL: globalURL,
            userPlistURL: userURL,
            loginItemStatus: .requiresApproval
        )
        XCTAssertTrue(both.hasDuplicatePlists)
        XCTAssertTrue(both.requiresBTMApproval)
        XCTAssertEqual(both.warnings.count, 2)
        XCTAssertTrue(both.warnings.contains(where: { $0.contains("0xa1") || $0.contains("approval") }))

        let clean = SharedLaunchAgent.audit(
            globalPlistURL: globalURL,
            userPlistURL: dir.appending(path: "missing-user.plist"),
            loginItemStatus: .enabled
        )
        XCTAssertFalse(clean.hasDuplicatePlists)
        XCTAssertFalse(clean.requiresBTMApproval)
        XCTAssertTrue(clean.warnings.isEmpty)
    }

    // MARK: - P2.7: Legacy HDMI / CEA-861 EDID parser

    func testLegacyHDMIPlistParserDetectsCEA861AndEncoding() throws {
        let fixture: [[String: Any]] = [
            [
                "IORegistryEntryName": "InternalPipe",
                "IsOverscanned": false,
                "ColorElements": [["PixelEncoding": 0]]
            ],
            [
                "IORegistryEntryName": "ExternalHDMIPipe",
                "HasHDMILegacyEDID": true,
                "IsOverscanned": true,
                "TimingElements": [["CEAShortID": 19]],
                "ColorElements": [["PixelEncoding": 0], ["PixelEncoding": 3]]
            ]
        ]
        let xml = try PropertyListSerialization.data(fromPropertyList: fixture, format: .xml, options: 0)
        let findings = LegacyHDMIDetector.parse(ioregPlistData: xml)
        XCTAssertEqual(findings.count, 1)
        XCTAssertTrue(findings[0].hasHDMILegacyEDID)
        XCTAssertEqual(findings[0].ceaShortIDs, [19])
        XCTAssertEqual(findings[0].isOverscanned, true)
        XCTAssertTrue(findings[0].pixelEncodings.contains("YCbCr"))
        XCTAssertTrue(findings[0].hint.contains("YPbPr"))
    }

    // MARK: - P2.8: Duplicate font checker using temp directories

    func testDuplicateFontCheckerDetectsDifferentSizesAndIgnoresIdenticalFiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "pagla-fonts-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let userDir = root.appending(path: "userFonts", directoryHint: .isDirectory)
        let systemDir = root.appending(path: "systemFonts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: systemDir, withIntermediateDirectories: true)

        // Exact same content & size -> NOT flagged as stale duplicate.
        try Data("identical".utf8).write(to: userDir.appending(path: "Same.ttf"))
        try Data("identical".utf8).write(to: systemDir.appending(path: "Same.ttf"))

        // Differing byte sizes -> FLAGGED.
        try Data("old-sf-pro-copy".utf8).write(to: userDir.appending(path: "SF-Pro-Test.otf"))
        try Data("newer-system-sf-pro-copy-larger".utf8).write(to: systemDir.appending(path: "SF-Pro-Test.otf"))

        // Unique user font -> NOT flagged.
        try Data("custom-user-font".utf8).write(to: userDir.appending(path: "Custom.ttf"))

        let duplicates = FontDuplicateChecker.scan(userFontsDir: userDir, systemFontsDir: systemDir)
        XCTAssertEqual(duplicates.map(\.filename), ["SF-Pro-Test.otf"])
        XCTAssertNotEqual(duplicates[0].userSize, duplicates[0].systemSize)
    }
}
