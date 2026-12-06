import CoreGraphics
import IOKit.graphics
import IOKit.i2c
import SwiftUI

struct BrightnessReading: Equatable {
    let current, maximum: Int
    var percent: Int { Int((100 * Double(current) / Double(maximum)).rounded()) }

    init(reply: [UInt8]) throws {
        guard reply.count == 11, reply[0] == 0x6e, reply[1] == 0x88, reply[2] == 2,
              reply[3] == 0, reply[4] == 0x10, reply.reduce(UInt8(0x50), ^) == 0 else {
            throw DisplayIssue("The monitor did not return a valid DDC/CI brightness reading.")
        }
        maximum = Int(reply[6]) * 256 + Int(reply[7])
        current = Int(reply[8]) * 256 + Int(reply[9])
        guard maximum > 0, current <= maximum else { throw DisplayIssue("Invalid hardware brightness range.") }
    }
}

// Serialize requests because DDC/CI has one pending reply per physical monitor.
actor BrightnessController {
    static let shared = BrightnessController()
    private func checkIdentity(_ display: Display) throws {
        let id = display.id
        var count: UInt32 = 0
        try checked(CGGetOnlineDisplayList(0, nil, &count), "Check connected monitors")
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count) + 1)
        let capacity = UInt32(ids.count)
        try checked(CGGetOnlineDisplayList(capacity, &ids, &count), "Match brightness target")
        let matches = ids.prefix(Int(count)).filter {
            CGDisplayVendorNumber($0) == display.hardware.vendor && CGDisplayModelNumber($0) == display.hardware.model &&
                CGDisplaySerialNumber($0) == display.hardware.serial
        }
        guard count < capacity, matches == [id] else { throw DisplayIssue("The DDC/CI monitor identity is ambiguous or offline.") }
        guard !display.builtIn, CGDisplayIsOnline(id) != 0, CGDisplayIsAsleep(id) == 0,
              CGDisplayVendorNumber(id) == display.hardware.vendor, CGDisplayModelNumber(id) == display.hardware.model,
              CGDisplaySerialNumber(id) == display.hardware.serial,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id),
              CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String == display.hardware.uuid else {
            throw DisplayIssue("The monitor changed or is asleep. Refresh and check again.")
        }
    }

    private func withBus<T>(_ display: Display, action: (OpaquePointer) throws -> T) throws -> T {
        try checkIdentity(display)
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOFramebuffer"), &iterator) == KERN_SUCCESS else {
            throw DisplayIssue("Public IOFramebuffer discovery is unavailable on this Mac. On Apple Silicon, external displays do not expose public I2C DDC/CI without private APIs; use the monitor’s physical buttons.")
        }
        defer { IOObjectRelease(iterator) }
        var matches: [io_service_t] = []
        defer { for service in matches { IOObjectRelease(service) } }
        while case let service = IOIteratorNext(iterator), service != 0 {
            let info = IODisplayCreateInfoDictionary(service, 0)?.takeRetainedValue() as? [String: Any]
            if let vendor = info?[kDisplayVendorID] as? NSNumber, let model = info?[kDisplayProductID] as? NSNumber,
               vendor.uint32Value == display.hardware.vendor, model.uint32Value == display.hardware.model,
               (info?[kDisplaySerialNumber] as? NSNumber)?.uint32Value ?? 0 == display.hardware.serial {
                matches.append(service)
            } else { IOObjectRelease(service) }
        }
        var buses: IOItemCount = 0
        guard matches.count == 1, IOFBGetI2CInterfaceCount(matches[0], &buses) == kIOReturnSuccess, buses == 1 else {
            throw DisplayIssue("No unique public IOFramebuffer DDC/CI bus is available for this connection. Apple Silicon external ports do not expose public I2C DDC/CI without private APIs; use the monitor’s physical buttons.")
        }
        var interface: io_service_t = 0
        guard IOFBCopyI2CInterfaceForBus(matches[0], 0, &interface) == kIOReturnSuccess else { throw DisplayIssue("Monitor bus unavailable.") }
        defer { IOObjectRelease(interface) }
        var connection: IOI2CConnectRef?
        guard IOI2CInterfaceOpen(interface, 0, &connection) == kIOReturnSuccess, let connection else { throw DisplayIssue("Monitor bus is busy or unavailable.") }
        defer { IOI2CInterfaceClose(connection, 0) }
        return try action(connection)
    }

    private func send(_ data: [UInt8], to bus: OpaquePointer) throws {
        let packet = data + [data.reduce(UInt8(0x6e), ^)]
        try packet.withUnsafeBytes { buffer in
            var request = IOI2CRequest()
            request.sendAddress = 0x6e
            request.sendTransactionType = UInt32(kIOI2CSimpleTransactionType)
            request.sendBuffer = UInt(bitPattern: buffer.baseAddress)
            request.sendBytes = UInt32(buffer.count)
            guard IOI2CSendRequest(bus, 0, &request) == kIOReturnSuccess, request.result == kIOReturnSuccess,
                  request.sendBytes == buffer.count else { throw DisplayIssue("The monitor did not accept the DDC/CI request.") }
        }
    }

    private func read(_ bus: OpaquePointer) throws -> BrightnessReading {
        try send([0x51, 0x82, 0x01, 0x10], to: bus)
        Thread.sleep(forTimeInterval: 0.06)
        var reply = [UInt8](repeating: 0, count: 11)
        try reply.withUnsafeMutableBytes { buffer in
            var request = IOI2CRequest()
            request.replyAddress = 0x6f
            request.replyTransactionType = UInt32(kIOI2CSimpleTransactionType)
            request.replyBuffer = UInt(bitPattern: buffer.baseAddress)
            request.replyBytes = UInt32(buffer.count)
            guard IOI2CSendRequest(bus, 0, &request) == kIOReturnSuccess, request.result == kIOReturnSuccess,
                  request.replyBytes == buffer.count else { throw DisplayIssue("No brightness reply. Check DDC/CI in the monitor menu.") }
        }
        return try BrightnessReading(reply: reply)
    }

    func probe(_ display: Display) throws -> BrightnessReading { try withBus(display, action: read) }

    func set(_ percent: Int, on display: Display) throws -> BrightnessReading {
        guard (10...100).contains(percent) else { throw DisplayIssue("Choose a brightness from 10% to 100%.") }
        return try withBus(display) { bus in
            let before = try read(bus)
            let raw = max(1, Int((Double(percent * before.maximum) / 100).rounded()))
            func write(_ value: Int) throws {
                Thread.sleep(forTimeInterval: 0.06)
                try checkIdentity(display)
                try send([0x51, 0x84, 0x03, 0x10, UInt8(value >> 8), UInt8(value & 255)], to: bus)
                Thread.sleep(forTimeInterval: 0.1)
            }
            do {
                try write(raw)
                let actual = try read(bus)
                guard actual.maximum == before.maximum, actual.current == raw else { throw DisplayIssue("Brightness readback differed.") }
                return actual
            } catch {
                let reason = error.localizedDescription
                do {
                    try write(before.current)
                    guard try read(bus) == before else { throw DisplayIssue("Brightness rollback did not match.") }
                } catch { throw DisplayIssue("\(reason) Previous brightness could not be verified. Use the monitor buttons.") }
                throw DisplayIssue("\(reason) Previous brightness restored.")
            }
        }
    }
}

struct BrightnessControl: View {
    let display: Display
    @State private var value = 50.0
    @State private var reading: BrightnessReading?
    @State private var busy = false
    @State private var note: String?
    var body: some View {
        VStack(alignment: .leading) {
            if let reading {
                Text("Hardware brightness · \(reading.percent)%")
                Slider(value: $value, in: 10...100, step: 1).accessibilityLabel("Target hardware brightness")
                Button("Apply \(Int(value))% brightness") { run(write: true) }
            }
            Button("Check hardware brightness") { run(write: false) }
            Text("Public DDC/CI uses IOFramebuffer I2C where supported by macOS; Apple Silicon Macs do not expose public DDC/CI buses over external ports without private APIs.")
                .font(PaglaDesign.caption)
                .foregroundStyle(PaglaDesign.muted)
            if let note { DesignWarning(text: note).textSelection(.enabled) }
        }.disabled(busy)
    }
    private func run(write: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await (write ? BrightnessController.shared.set(Int(value), on: display) : BrightnessController.shared.probe(display))
                reading = result
                value = Double(max(10, result.percent))
                note = nil
            } catch { reading = nil; note = error.localizedDescription }
        }
    }
}
