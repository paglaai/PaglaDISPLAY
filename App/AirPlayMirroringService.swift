import AppKit
import ApplicationServices
import Foundation

extension AirPlayVNCService {
    // MARK: - AirPlay Control Center Accessibility Scripting

    @MainActor
    static func connectAirPlayTarget(
        named rawName: String,
        promptForAccessibility: Bool = false
    ) async throws -> AirPlayConnectResult {
        let targetName = try AirPlayTargetLibrary.validateName(rawName)

        guard WorkspaceManager.isAccessibilityTrusted(prompt: promptForAccessibility) else {
            _ = SystemControl.openDisplaySettings()
            return AirPlayConnectResult(
                targetName: targetName,
                connected: false,
                usedFallback: true,
                message: "Accessibility permission is off. Opened Display Settings so you can choose \"\(targetName)\" under Screen Mirroring."
            )
        }

        guard let controlCenter = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first else {
            _ = SystemControl.openDisplaySettings()
            return AirPlayConnectResult(
                targetName: targetName,
                connected: false,
                usedFallback: true,
                message: "Control Center is unavailable. Opened Display Settings for manual Screen Mirroring."
            )
        }

        let appElement = AXUIElementCreateApplication(controlCenter.processIdentifier)
        let openedMirroringDirectly = pressMenuBarItem(in: appElement, matchingAnyOf: ["Screen Mirroring"])
        if !openedMirroringDirectly {
            guard pressMenuBarItem(in: appElement, matchingAnyOf: ["Control Center"]) else {
                _ = SystemControl.openDisplaySettings()
                return AirPlayConnectResult(
                    targetName: targetName,
                    connected: false,
                    usedFallback: true,
                    message: "Could not locate Screen Mirroring in the menu bar. Opened Display Settings instead."
                )
            }
            try await Task.sleep(for: .milliseconds(350))
            guard let mirroringButton = findElement(in: appElement, matchingName: "Screen Mirroring") else {
                _ = SystemControl.openDisplaySettings()
                return AirPlayConnectResult(
                    targetName: targetName,
                    connected: false,
                    usedFallback: true,
                    message: "Could not locate Screen Mirroring inside Control Center. Opened Display Settings instead."
                )
            }
            _ = AXUIElementPerformAction(mirroringButton, kAXPressAction as CFString)
            try await Task.sleep(for: .milliseconds(350))
        } else {
            try await Task.sleep(for: .milliseconds(350))
        }

        if let targetElement = findElement(in: appElement, matchingName: targetName) {
            let status = AXUIElementPerformAction(targetElement, kAXPressAction as CFString)
            if status == .success {
                return AirPlayConnectResult(
                    targetName: targetName,
                    connected: true,
                    usedFallback: false,
                    message: "Requested Screen Mirroring connection to \"\(targetName)\"."
                )
            }
        }

        return AirPlayConnectResult(
            targetName: targetName,
            connected: false,
            usedFallback: true,
            message: "Could not find \"\(targetName)\" in Screen Mirroring. Make sure the TV or AirPlay display is awake and on the same network."
        )
    }

    private static func pressMenuBarItem(in appElement: AXUIElement, matchingAnyOf names: [String]) -> Bool {
        for attr in [kAXExtrasMenuBarAttribute, kAXMenuBarAttribute] {
            var barRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, attr as CFString, &barRef) == .success,
                  let bar = barRef,
                  CFGetTypeID(bar) == AXUIElementGetTypeID() else {
                continue
            }
            let barElement = unsafeDowncast(bar, to: AXUIElement.self)
            for name in names {
                if let item = findElement(in: barElement, matchingName: name, maxVisited: 120, maxDepth: 4) {
                    if AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func findElement(
        in root: AXUIElement,
        matchingName name: String,
        maxVisited: Int = 400,
        maxDepth: Int = 12
    ) -> AXUIElement? {
        let needle = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }

        var queue: [(element: AXUIElement, depth: Int)] = []
        var windowRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &windowRef) == .success,
           let windows = windowRef as? [AXUIElement], !windows.isEmpty {
            for win in windows {
                queue.append((win, 0))
            }
        } else {
            queue.append((root, 0))
        }

        var visited = 0
        var head = 0
        while head < queue.count && visited < maxVisited {
            let (current, depth) = queue[head]
            head += 1
            visited += 1

            if elementMatches(current, needle: needle) {
                return current
            }
            guard depth < maxDepth else { continue }

            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    private static func elementMatches(_ element: AXUIElement, needle: String) -> Bool {
        let lowerNeedle = needle.lowercased()
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXValueAttribute] {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
               let text = ref as? String {
                let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.caseInsensitiveCompare(needle) == .orderedSame ||
                    cleaned.lowercased().hasPrefix(lowerNeedle + ",") {
                    return true
                }
            }
        }
        return false
    }
}
