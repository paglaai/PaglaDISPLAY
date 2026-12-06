import XCTest
@testable import PaglaDISPLAY

final class BrightnessAndSystemTests: XCTestCase {
    @MainActor
    func testApplyAppearanceDoesNotDisableAutoSwitchWhenAppleScriptDenied() {
        for preference in [SystemAppearancePreference.light, .dark] {
            var setAutoSwitchCalls: [Bool] = []
            var capturedScripts: [String] = []

            let result = SystemControl.applyAppearance(
                preference,
                runScript: { script in
                    capturedScripts.append(script)
                    return (-1743, "Not authorized")
                },
                setAutoSwitch: { enabled in
                    setAutoSwitchCalls.append(enabled)
                }
            )

            XCTAssertFalse(result.succeeded)
            XCTAssertTrue(result.permissionDenied)
            XCTAssertTrue(result.usedAppleEvents)
            XCTAssertEqual(result.applied, preference)
            XCTAssertTrue(result.message.contains("Automation permission"))
            XCTAssertEqual(capturedScripts.count, 1)
            XCTAssertTrue(setAutoSwitchCalls.isEmpty)
        }
    }

    @MainActor
    func testApplyAppearanceDoesNotDisableAutoSwitchOnNonPermissionAppleScriptError() {
        var setAutoSwitchCalled = false

        let result = SystemControl.applyAppearance(
            .dark,
            runScript: { _ in (-1712, "AppleEvent timed out") },
            setAutoSwitch: { _ in setAutoSwitchCalled = true }
        )

        XCTAssertFalse(result.succeeded)
        XCTAssertFalse(result.permissionDenied)
        XCTAssertTrue(result.usedAppleEvents)
        XCTAssertEqual(result.applied, .dark)
        XCTAssertTrue(result.message.contains("-1712"))
        XCTAssertFalse(setAutoSwitchCalled)
    }

    @MainActor
    func testApplyAppearanceLightAndDarkDisableAutoSwitchOnlyAfterAppleScriptSucceeds() {
        for preference in [SystemAppearancePreference.light, .dark] {
            var events: [String] = []
            var setAutoSwitchArgs: [Bool] = []
            var capturedScripts: [String] = []

            let result = SystemControl.applyAppearance(
                preference,
                runScript: { script in
                    events.append("runScript")
                    capturedScripts.append(script)
                    return nil
                },
                setAutoSwitch: { enabled in
                    events.append("setAutoSwitch(\(enabled))")
                    setAutoSwitchArgs.append(enabled)
                }
            )

            XCTAssertTrue(result.succeeded)
            XCTAssertFalse(result.permissionDenied)
            XCTAssertTrue(result.usedAppleEvents)
            XCTAssertEqual(result.applied, preference)
            XCTAssertEqual(capturedScripts.count, 1)
            XCTAssertTrue(capturedScripts[0].contains(preference == .dark ? "true" : "false"))
            XCTAssertEqual(setAutoSwitchArgs, [false])
            XCTAssertEqual(events, ["runScript", "setAutoSwitch(false)"])
        }
    }

    @MainActor
    func testApplyAppearanceSystemEnablesAutoSwitchWithoutAppleEvents() {
        var runScriptCalled = false
        var setAutoSwitchArgs: [Bool] = []

        let result = SystemControl.applyAppearance(
            .system,
            runScript: { _ in
                runScriptCalled = true
                return nil
            },
            setAutoSwitch: { enabled in
                setAutoSwitchArgs.append(enabled)
            }
        )

        XCTAssertTrue(result.succeeded)
        XCTAssertFalse(result.usedAppleEvents)
        XCTAssertFalse(result.permissionDenied)
        XCTAssertEqual(result.applied, .system)
        XCTAssertFalse(runScriptCalled)
        XCTAssertEqual(setAutoSwitchArgs, [true])
    }

    func testBrightnessReadingRejectsTruncatedInvalidRangeAndCorruptChecksum() throws {
        func makeReply(
            header0: UInt8 = 0x6e,
            maximum: UInt16 = 1000,
            current: UInt16 = 1000
        ) -> [UInt8] {
            let payload: [UInt8] = [
                header0, 0x88, 0x02, 0x00, 0x10, 0x00,
                UInt8(maximum >> 8), UInt8(maximum & 0xff),
                UInt8(current >> 8), UInt8(current & 0xff)
            ]
            return payload + [payload.reduce(UInt8(0x50), ^)]
        }

        // Valid 100% and 0% 16-bit boundary readings
        let full = try BrightnessReading(reply: makeReply(maximum: 1000, current: 1000))
        XCTAssertEqual(full.maximum, 1000)
        XCTAssertEqual(full.current, 1000)
        XCTAssertEqual(full.percent, 100)

        let zero = try BrightnessReading(reply: makeReply(maximum: 255, current: 0))
        XCTAssertEqual(zero.percent, 0)

        // Boundary range rejections: max == 0 and current > max
        XCTAssertThrowsError(try BrightnessReading(reply: makeReply(maximum: 0, current: 0)))
        XCTAssertThrowsError(try BrightnessReading(reply: makeReply(maximum: 0, current: 1)))
        XCTAssertThrowsError(try BrightnessReading(reply: makeReply(maximum: 255, current: 256)))

        // Frame format and checksum rejections
        let valid = makeReply(maximum: 100, current: 50)
        XCTAssertThrowsError(try BrightnessReading(reply: Array(valid.dropLast())))
        XCTAssertThrowsError(try BrightnessReading(reply: valid + [0x00]))
        XCTAssertThrowsError(try BrightnessReading(reply: makeReply(header0: 0x6f, maximum: 100, current: 50)))

        var corruptChecksum = valid
        corruptChecksum[10] ^= 0xff
        XCTAssertThrowsError(try BrightnessReading(reply: corruptChecksum))
    }

    func testDisplayIntentsEnumMappings() {
        XCTAssertEqual(AppearanceOption.light.preference, .light)
        XCTAssertEqual(AppearanceOption.dark.preference, .dark)
        XCTAssertEqual(AppearanceOption.auto.preference, .system)

        XCTAssertEqual(WorkspaceSplitOption.left.tileLayout, .leftHalf)
        XCTAssertEqual(WorkspaceSplitOption.right.tileLayout, .rightHalf)
        XCTAssertEqual(WorkspaceSplitOption.full.tileLayout, .fullScreen)
        XCTAssertEqual(WorkspaceSplitOption.center.tileLayout, .center)
    }
}
