import AppKit
import ApplicationServices

enum WorkspaceTileLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case leftHalf
    case rightHalf
    case fullScreen
    case center

    var id: Self { self }

    var title: String {
        switch self {
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        case .fullScreen: "Full Screen"
        case .center: "Center"
        }
    }
}

struct WorkspaceOperationReport: Equatable, Sendable {
    let windowsMoved: Int
    let appsTouched: [String]
    let message: String
}

enum WorkspaceManager {
    // MARK: - Pure Geometry (AX top-left coordinate space)

    nonisolated static func axVisibleFrame(
        screenFrame: CGRect,
        visibleFrame: CGRect,
        primaryScreenHeight: CGFloat
    ) -> CGRect {
        let _ = screenFrame
        return CGRect(
            x: visibleFrame.minX,
            y: primaryScreenHeight - visibleFrame.maxY,
            width: visibleFrame.width,
            height: visibleFrame.height
        )
    }

    nonisolated static func tiledFrame(
        layout: WorkspaceTileLayout,
        in visibleBounds: CGRect,
        padding: CGFloat = 0
    ) -> CGRect {
        guard visibleBounds.width > 0, visibleBounds.height > 0 else { return .zero }
        let p = max(0, min(padding, min(visibleBounds.width, visibleBounds.height) / 4))
        let innerHeight = max(1, visibleBounds.height - p * 2)

        switch layout {
        case .leftHalf:
            let w = max(1, floor((visibleBounds.width - p * 3) / 2))
            return CGRect(x: visibleBounds.minX + p, y: visibleBounds.minY + p, width: w, height: innerHeight)

        case .rightHalf:
            let leftW = max(1, floor((visibleBounds.width - p * 3) / 2))
            let x = visibleBounds.minX + p * 2 + leftW
            let rightW = max(1, visibleBounds.maxX - p - x)
            return CGRect(x: x, y: visibleBounds.minY + p, width: rightW, height: innerHeight)

        case .fullScreen:
            let w = max(1, visibleBounds.width - p * 2)
            return CGRect(x: visibleBounds.minX + p, y: visibleBounds.minY + p, width: w, height: innerHeight)

        case .center:
            let targetW = min(visibleBounds.width - p * 2, max(min(480, visibleBounds.width), floor(visibleBounds.width * 0.72)))
            let targetH = min(innerHeight, max(min(360, innerHeight), floor(innerHeight * 0.78)))
            let x = visibleBounds.minX + floor((visibleBounds.width - targetW) / 2)
            let y = visibleBounds.minY + floor((visibleBounds.height - targetH) / 2)
            return CGRect(x: x, y: y, width: max(1, targetW), height: max(1, targetH))
        }
    }

    nonisolated static func isWindowVisible(
        _ windowFrame: CGRect,
        on usableBounds: [CGRect],
        minimumVisibleIntersection: CGFloat = 40
    ) -> Bool {
        guard windowFrame.width > 0, windowFrame.height > 0, !usableBounds.isEmpty else { return false }
        let minW = min(minimumVisibleIntersection, windowFrame.width)
        let minH = min(minimumVisibleIntersection, windowFrame.height)
        let titleBarStrip = CGRect(
            x: windowFrame.minX,
            y: windowFrame.minY,
            width: windowFrame.width,
            height: min(32, windowFrame.height)
        )
        let minTitleH = min(8, titleBarStrip.height)

        return usableBounds.contains { bounds in
            let bodyHit = windowFrame.intersection(bounds)
            guard !bodyHit.isNull, bodyHit.width >= minW, bodyHit.height >= minH else { return false }
            let titleHit = titleBarStrip.intersection(bounds)
            return !titleHit.isNull && titleHit.width >= minW && titleHit.height >= minTitleH
        }
    }

    nonisolated static func rescueFrame(
        _ windowFrame: CGRect,
        onto primaryBounds: CGRect,
        usableBounds: [CGRect] = []
    ) -> CGRect? {
        guard primaryBounds.width > 0, primaryBounds.height > 0,
              windowFrame.width > 0, windowFrame.height > 0 else {
            return nil
        }
        let screens = usableBounds.isEmpty ? [primaryBounds] : usableBounds
        if isWindowVisible(windowFrame, on: screens) {
            return nil
        }
        let w = min(windowFrame.width, primaryBounds.width)
        let h = min(windowFrame.height, primaryBounds.height)
        let x = min(max(windowFrame.minX, primaryBounds.minX), primaryBounds.maxX - w)
        let y = min(max(windowFrame.minY, primaryBounds.minY), primaryBounds.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - Accessibility Control

    @MainActor
    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    @MainActor
    static func usableScreenBounds(
        builtInMarkedUnusable: Bool = DisplayService.builtInMarkedUnusable
    ) -> (primary: CGRect, all: [CGRect])? {
        let screens = NSScreen.screens
        guard let firstScreen = screens.first else { return nil }
        let primaryHeight = firstScreen.frame.height
        let builtInIDs = Set((try? DisplayService.inventory().filter(\.builtIn).map(\.id)) ?? [])

        let candidates: [NSScreen]
        if builtInMarkedUnusable {
            let externals = screens.filter { screen in
                guard let id = screen.displayID else { return true }
                return !builtInIDs.contains(id)
            }
            candidates = externals.isEmpty ? screens : externals
        } else {
            candidates = screens
        }

        let axBounds = candidates.map {
            axVisibleFrame(screenFrame: $0.frame, visibleFrame: $0.visibleFrame, primaryScreenHeight: primaryHeight)
        }
        guard let primary = axBounds.first else { return nil }
        return (primary, axBounds)
    }

    @MainActor
    @discardableResult
    static func gatherOffScreenWindows(
        promptIfNeeded: Bool = false,
        builtInMarkedUnusable: Bool = DisplayService.builtInMarkedUnusable
    ) throws -> WorkspaceOperationReport {
        guard isAccessibilityTrusted(prompt: promptIfNeeded) else {
            throw DisplayIssue("Accessibility permission is required to gather off-screen windows. Enable PaglaDISPLAY in System Settings → Privacy & Security → Accessibility.")
        }
        guard let bounds = usableScreenBounds(builtInMarkedUnusable: builtInMarkedUnusable) else {
            throw DisplayIssue("No visible screen is available to gather windows onto.")
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != selfPID
        }

        var moved = 0
        var touchedApps: [String] = []

        for app in apps {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else {
                continue
            }

            var movedForApp = 0
            for window in windows {
                guard isStandardVisibleWindow(window),
                      let frame = readFrame(of: window),
                      let rescued = rescueFrame(frame, onto: bounds.primary, usableBounds: bounds.all) else {
                    continue
                }
                if writeFrame(rescued, to: window) {
                    moved += 1
                    movedForApp += 1
                }
            }
            if movedForApp > 0 {
                touchedApps.append(app.localizedName ?? "App (\(app.processIdentifier))")
            }
        }

        let message = moved == 0
            ? "All visible windows are already on screen."
            : "Gathered \(moved) off-screen window(s) onto the visible screen."
        return WorkspaceOperationReport(windowsMoved: moved, appsTouched: touchedApps, message: message)
    }

    @MainActor
    @discardableResult
    static func tileFrontmostWindow(
        _ layout: WorkspaceTileLayout,
        promptIfNeeded: Bool = false,
        padding: CGFloat = 0,
        builtInMarkedUnusable: Bool = DisplayService.builtInMarkedUnusable
    ) throws -> WorkspaceOperationReport {
        guard isAccessibilityTrusted(prompt: promptIfNeeded) else {
            throw DisplayIssue("Accessibility permission is required to tile windows. Enable PaglaDISPLAY in System Settings → Privacy & Security → Accessibility.")
        }
        guard let bounds = usableScreenBounds(builtInMarkedUnusable: builtInMarkedUnusable) else {
            throw DisplayIssue("No visible screen is available for window tiling.")
        }

        guard let (appName, window) = targetFrontmostWindow() else {
            throw DisplayIssue("No eligible application window is open to tile.")
        }

        let currentFrame = readFrame(of: window)
        let targetScreenBounds = currentFrame.flatMap { frame in
            bounds.all.first { !$0.intersection(frame).isNull }
        } ?? bounds.primary

        let targetFrame = tiledFrame(layout: layout, in: targetScreenBounds, padding: padding)
        guard writeFrame(targetFrame, to: window) else {
            throw DisplayIssue("Could not resize or move the window for \(appName).")
        }
        return WorkspaceOperationReport(
            windowsMoved: 1,
            appsTouched: [appName],
            message: "Tiled \(appName) to \(layout.title)."
        )
    }

    @MainActor
    @discardableResult
    static func tileSideBySide(
        promptIfNeeded: Bool = false,
        padding: CGFloat = 0,
        builtInMarkedUnusable: Bool = DisplayService.builtInMarkedUnusable
    ) throws -> WorkspaceOperationReport {
        guard isAccessibilityTrusted(prompt: promptIfNeeded) else {
            throw DisplayIssue("Accessibility permission is required to tile windows. Enable PaglaDISPLAY in System Settings → Privacy & Security → Accessibility.")
        }
        guard let bounds = usableScreenBounds(builtInMarkedUnusable: builtInMarkedUnusable) else {
            throw DisplayIssue("No visible screen is available for window tiling.")
        }

        let windows = collectTopTwoWindows()
        guard let first = windows.first else {
            throw DisplayIssue("No eligible application windows are open to tile.")
        }

        var moved = 0
        var touched: [String] = []
        let leftFrame = tiledFrame(layout: .leftHalf, in: bounds.primary, padding: padding)
        if writeFrame(leftFrame, to: first.window) {
            moved += 1
            touched.append(first.appName)
        }
        if windows.count >= 2 {
            let second = windows[1]
            let rightFrame = tiledFrame(layout: .rightHalf, in: bounds.primary, padding: padding)
            if writeFrame(rightFrame, to: second.window) {
                moved += 1
                if !touched.contains(second.appName) { touched.append(second.appName) }
            }
        }
        guard moved > 0 else {
            throw DisplayIssue("Could not tile active windows.")
        }
        return WorkspaceOperationReport(
            windowsMoved: moved,
            appsTouched: touched,
            message: moved == 2 ? "Tiled two windows side-by-side." : "Tiled \(first.appName) to Left Half."
        )
    }

    // MARK: - AXUIElement Helpers

    @MainActor
    private static func targetFrontmostWindow() -> (appName: String, window: AXUIElement)? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != selfPID,
           !front.isTerminated,
           let window = primaryWindow(for: front) {
            return (front.localizedName ?? "Active App", window)
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != selfPID {
            if let window = primaryWindow(for: app) {
                return (app.localizedName ?? "App", window)
            }
        }
        return nil
    }

    @MainActor
    private static func collectTopTwoWindows() -> [(appName: String, window: AXUIElement)] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var orderedApps: [NSRunningApplication] = []
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular,
           !front.isTerminated,
           front.processIdentifier != selfPID {
            orderedApps.append(front)
        }
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated && app.processIdentifier != selfPID {
            if !orderedApps.contains(where: { $0.processIdentifier == app.processIdentifier }) {
                orderedApps.append(app)
            }
        }

        var result: [(String, AXUIElement)] = []
        for app in orderedApps {
            let appEl = AXUIElementCreateApplication(app.processIdentifier)
            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else { continue }
            for w in windows where isStandardVisibleWindow(w) {
                result.append((app.localizedName ?? "App", w))
                if result.count == 2 { return result }
            }
        }
        return result
    }

    private static func primaryWindow(for app: NSRunningApplication) -> AXUIElement? {
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
           let focused = focusedRef,
           CFGetTypeID(focused) == AXUIElementGetTypeID() {
            let el = unsafeDowncast(focused, to: AXUIElement.self)
            if isStandardVisibleWindow(el) { return el }
        }
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement] else {
            return nil
        }
        return windows.first(where: isStandardVisibleWindow)
    }

    private static func isStandardVisibleWindow(_ window: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXRoleAttribute as CFString, &roleRef) == .success,
              let role = roleRef as? String,
              role == kAXWindowRole else {
            return false
        }
        var minimizedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimizedRef) == .success,
           let minimized = minimizedRef as? Bool, minimized {
            return false
        }
        var posSettable = DarwinBoolean(false)
        AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &posSettable)
        return posSettable.boolValue
    }

    private static func readFrame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        let axPos = unsafeDowncast(posVal, to: AXValue.self)
        let axSize = unsafeDowncast(sizeVal, to: AXValue.self)
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(axPos, .cgPoint, &origin),
              AXValueGetValue(axSize, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: origin, size: size)
    }

    private static func writeFrame(_ frame: CGRect, to window: AXUIElement) -> Bool {
        var origin = frame.origin
        var size = frame.size
        guard let posVal = AXValueCreate(.cgPoint, &origin),
              let sizeVal = AXValueCreate(.cgSize, &size) else {
            return false
        }
        let sizeStatus = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        let posStatus = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posVal)
        // Re-apply size after position in case moving across monitors changed window constraints.
        _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeVal)
        return posStatus == .success || sizeStatus == .success
    }
}
