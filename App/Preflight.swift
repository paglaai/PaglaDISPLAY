import AppKit
import Darwin
import IOKit
import OpenDirectory
import SwiftUI

struct MachineInventory: Sendable {
    let model, processor, account: String
    let accounts, inputDevices: [String]
    let notes: [String]
    let scanned: Date

    static func scan() -> Self {
        var notes: [String] = []
        var accounts: [String] = []
        do {
            let node = try ODNode(session: ODSession.default(), type: UInt32(kODNodeTypeLocalNodes))
            let attributes: [String] = [kODAttributeTypeRecordName, kODAttributeTypeUniqueID, "dsAttrTypeNative:IsHidden"]
            let query = try ODQuery(node: node, forRecordTypes: kODRecordTypeUsers, attribute: nil,
                                    matchType: UInt32(kODMatchAny), queryValues: nil,
                                    returnAttributes: attributes, maximumResults: 0)
            for case let record as ODRecord in try query.resultsAllowingPartial(false) {
                let attrs = try record.recordDetails(forAttributes: attributes)
                let id = (attrs[kODAttributeTypeUniqueID] as? [String])?.first.flatMap(Int.init) ?? -1
                if id >= 500, !record.recordName.hasPrefix("_"),
                   (attrs["dsAttrTypeNative:IsHidden"] as? [String])?.first != "1" { accounts.append(record.recordName) }
            }
        } catch { notes.append("Local account directory unavailable. The current account is shown.") }

        var devices: Set<String> = []
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDDevice"), &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                if property("PrimaryUsagePage") as? Int == 1,
                   let usage = property("PrimaryUsage") as? Int, [1, 2, 6, 7].contains(usage) {
                    devices.insert(property("Product") as? String ?? (usage >= 6 ? "Keyboard" : "Pointing device"))
                }
            }
        } else { notes.append("Input-device registry unavailable.") }
        return Self(model: sysctlText("hw.model") ?? "Unavailable", processor: sysctlText("machdep.cpu.brand_string") ?? "Unavailable",
                    account: NSUserName(), accounts: accounts.sorted(), inputDevices: devices.sorted(), notes: notes, scanned: .now)
    }

    private static func sysctlText(_ key: String) -> String? {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, (1...1024).contains(size) else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
}

private struct ActivitySample {
    let ticks: [UInt32]?
    let wiredBytes: UInt64?

    static func read() -> Self {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var cpu = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.size)
        let cpuResult = withUnsafeMutablePointer(to: &cpu) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        var vm = vm_statistics64()
        count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let memoryResult = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        let (user, system, idle, nice) = cpu.cpu_ticks
        return Self(ticks: cpuResult == KERN_SUCCESS ? [user, system, idle, nice] : nil,
                    wiredBytes: memoryResult == KERN_SUCCESS ? UInt64(vm.wire_count) * UInt64(getpagesize()) : nil)
    }
    func utilization(since previous: Self?) -> String? {
        guard let ticks, let old = previous?.ticks else { return nil }
        let delta = zip(ticks, old).map { UInt64($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return nil }
        return (1 - Double(delta[2]) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
    }
}

struct PreflightView: View {
    @ObservedObject var model: Monitor
    @ObservedObject var controls: Controls
    let openDisplays, openAppearance: () -> Void
    @State private var utilization = "Sampling…"
    @State private var wired = "Sampling…"
    @Environment(\.controlActiveState) private var activeState
    var body: some View {
        DisplayStatusWidget(model: model, controls: controls)
        DesignSection("Recommended for this setup") {
            Text(model.recommendation)
            let layout = try? Layout(displays: model.displays, selected: nil)
            if let layout, let saved = controls.presets.preferred(for: layout) {
                LabeledContent("Your default", value: saved.name)
                Button("Preview default…") { controls.requestPreset(saved) }.disabled(controls.presetIssue(saved, displays: model.displays) != nil)
            } else if let layout {
                Button("Preview recommendation…", action: controls.requestRecommendation)
                    .disabled((try? layout.recommended(displays: model.displays).matches(layout)) == true)
            }
        }
        DesignSection("Quick settings") {
            LabeledContent("Desktop", value: model.topology)
            LabeledContent("Wallpaper preference", value: controls.profile.wallpaperPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "System managed")
            HStack {
                Button("Display settings", action: openDisplays)
                Button("Appearance and login", action: openAppearance)
            }
        }
        DesignSection("Mac and devices") {
            if let machine = model.machine {
                LabeledContent("Mac model", value: machine.model)
                LabeledContent("Processor", value: machine.processor)
                LabeledContent("macOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Current account", value: machine.account)
                DisclosureGroup("Local user accounts (\(machine.accounts.count))") {
                    Text(machine.accounts.isEmpty ? "No visible local user records returned." : machine.accounts.joined(separator: ", "))
                }
                LabeledContent("Keyboards and pointers", value: machine.inputDevices.isEmpty ? "None identified" : machine.inputDevices.joined(separator: ", "))
                LabeledContent("Displays", value: model.displays.map(\.name).joined(separator: ", "))
                ForEach(machine.notes, id: \.self) { DesignWarning(text: $0) }
                LabeledContent("Last scan", value: machine.scanned.formatted())
            } else { ProgressView("Reading local hardware…") }
            Button("Rescan hardware and accounts", action: model.scanMachine)
        }
        DesignSection("System activity") {
            LabeledContent("System CPU in use", value: utilization)
            LabeledContent("Wired memory", value: wired)
            LabeledContent("Installed memory", value: Int64(ProcessInfo.processInfo.physicalMemory).formatted(.byteCount(style: .memory)))
            LabeledContent("Low Power Mode", value: ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off")
            HStack {
                Button("Activity Monitor…") {
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor"),
                          NSWorkspace.shared.open(url) else { model.report("Activity Monitor could not be opened."); return }
                }
                Button("System Settings…") { AppearanceService.settings(monitor: model) }
            }
        }.task(id: activeState) {
            guard activeState != .inactive else { return }
            var last: ActivitySample?
            while !Task.isCancelled {
                let sample = ActivitySample.read()
                utilization = sample.utilization(since: last) ?? (sample.ticks == nil ? "Unavailable" : "Sampling…")
                wired = sample.wiredBytes.map { Int64($0).formatted(.byteCount(style: .memory)) } ?? "Unavailable"
                last = sample
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }
}
