import Darwin
import Foundation

enum VNCInterfaceKind: String, Codable, Equatable, Sendable {
    case tailscale
    case localNetwork
    case loopback

    var title: String {
        switch self {
        case .tailscale: "Tailscale"
        case .localNetwork: "Local Network"
        case .loopback: "Loopback"
        }
    }
}

struct VNCEndpoint: Identifiable, Codable, Equatable, Sendable {
    var id: String { "\(interfaceName)-\(host)-\(port)" }
    let interfaceName: String
    let kind: VNCInterfaceKind
    let host: String
    let port: Int
    let url: URL
}

struct VNCReadinessStatus: Equatable, Sendable {
    let screenSharingListening: Bool
    let port: Int
    let endpoints: [VNCEndpoint]
    let preferredURL: URL?
    let summary: String
}

enum AirPlayVNCService {
    static let defaultVNCPort = 5900
    static let adminEnableScreenSharingCommand =
        "sudo launchctl enable system/com.apple.screensharing && sudo launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.screensharing.plist"

    // MARK: - VNC Validation & URL Formatting

    nonisolated static func validatePort(_ port: Int) throws -> Int {
        guard (1...65535).contains(port) else {
            throw DisplayIssue("VNC port must be between 1 and 65535.")
        }
        return port
    }

    nonisolated static func isValidIPv4(_ host: String) -> Bool {
        var addr = in_addr()
        return host.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }

    nonisolated static func validateHost(_ raw: String) throws -> String {
        let host = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...253).contains(host.count),
              !host.contains("@"),
              !host.contains("/"),
              !host.contains("\\"),
              !host.contains("?"),
              !host.contains("#"),
              !host.contains(":"),
              host.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              host.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DisplayIssue("Invalid VNC host address.")
        }
        if isValidIPv4(host) {
            return host
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty,
              labels.allSatisfy({ label in
                  (1...63).contains(label.count) &&
                  !label.hasPrefix("-") &&
                  !label.hasSuffix("-") &&
                  label.unicodeScalars.allSatisfy {
                      ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "-"
                  }
              }) else {
            throw DisplayIssue("Invalid VNC hostname.")
        }
        return host
    }

    nonisolated static func classifyIPv4(_ ipString: String, interfaceName: String) -> VNCInterfaceKind? {
        var addr = in_addr()
        guard ipString.withCString({ inet_pton(AF_INET, $0, &addr) == 1 }) else { return nil }
        let ip = UInt32(bigEndian: addr.s_addr)

        // Exclude 0.0.0.0/8, 169.254.0.0/16 (link-local), and multicast/reserved (>= 224.0.0.0).
        if (ip & 0xFF00_0000) == 0 || (ip & 0xFFFF_0000) == 0xA9FE_0000 || ip >= 0xE000_0000 {
            return nil
        }
        if (ip & 0xFF00_0000) == 0x7F00_0000 {
            return .loopback
        }
        // Tailscale uses CGNAT 100.64.0.0/10 (typically on utun* interfaces).
        if (ip & 0xFFC0_0000) == 0x6440_0000 {
            return .tailscale
        }
        let _ = interfaceName
        return .localNetwork
    }

    nonisolated static func vncURL(
        host: String,
        port: Int = defaultVNCPort,
        includeStandardPort: Bool = false
    ) throws -> URL {
        let validHost = try validateHost(host)
        let validPort = try validatePort(port)
        var components = URLComponents()
        components.scheme = "vnc"
        components.host = validHost
        if includeStandardPort || validPort != defaultVNCPort {
            components.port = validPort
        }
        guard let url = components.url else {
            throw DisplayIssue("Could not construct VNC URL.")
        }
        return url
    }

    nonisolated static func activeIPv4Endpoints(
        port: Int = defaultVNCPort,
        includeLoopback: Bool = false
    ) throws -> [VNCEndpoint] {
        let validPort = try validatePort(port)
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(first) }

        var endpoints: [VNCEndpoint] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cursor {
            defer { cursor = ptr.pointee.ifa_next }
            let flags = Int32(ptr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  let sa = ptr.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }
            if !includeLoopback && (flags & IFF_LOOPBACK) != 0 {
                continue
            }

            let ifName = String(cString: ptr.pointee.ifa_name)
            var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            let ipString = buffer.withUnsafeBufferPointer { buf -> String in
                guard let base = buf.baseAddress else { return "" }
                return String(cString: base)
            }
            guard let kind = classifyIPv4(ipString, interfaceName: ifName) else { continue }
            if !includeLoopback && kind == .loopback { continue }
            if let url = try? vncURL(host: ipString, port: validPort) {
                let candidate = VNCEndpoint(interfaceName: ifName, kind: kind, host: ipString, port: validPort, url: url)
                if !endpoints.contains(where: { $0.host == candidate.host && $0.port == candidate.port }) {
                    endpoints.append(candidate)
                }
            }
        }

        return endpoints.sorted { lhs, rhs in
            if lhs.kind != rhs.kind {
                return priority(lhs.kind) < priority(rhs.kind)
            }
            return lhs.interfaceName < rhs.interfaceName
        }
    }

    nonisolated private static func priority(_ kind: VNCInterfaceKind) -> Int {
        switch kind {
        case .tailscale: 0
        case .localNetwork: 1
        case .loopback: 2
        }
    }

    nonisolated static func isPortListening(
        host: String = "127.0.0.1",
        port: Int = defaultVNCPort,
        timeoutMilliseconds: Int = 350
    ) -> Bool {
        guard isValidIPv4(host), (1...65535).contains(port) else { return false }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let currentFlags = Darwin.fcntl(fd, F_GETFL, 0)
        guard currentFlags >= 0,
              Darwin.fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) == 0 else {
            return false
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        guard host.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) == 1 }) else {
            return false
        }

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult == 0 {
            return true
        }
        guard errno == EINPROGRESS else {
            return false
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let polled = Darwin.poll(&pfd, 1, Int32(max(50, min(timeoutMilliseconds, 2000))))
        guard polled > 0, (pfd.revents & Int16(POLLOUT)) != 0 else {
            return false
        }

        var socketError: Int32 = 0
        var errorLen = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLen) == 0 else {
            return false
        }
        return socketError == 0
    }

    static func probeVNCReadiness(port: Int = defaultVNCPort) async -> VNCReadinessStatus {
        let validPort = (try? validatePort(port)) ?? defaultVNCPort
        return await Task.detached(priority: .utility) {
            let listening = isPortListening(host: "127.0.0.1", port: validPort)
            let endpoints = (try? activeIPv4Endpoints(port: validPort)) ?? []
            let preferred = endpoints.first?.url
            let summary: String
            if listening, let preferred {
                summary = "Screen Sharing is listening on port \(validPort). Connect from mobile VNC via \(preferred.absoluteString)."
            } else if listening {
                summary = "Screen Sharing is listening on port \(validPort), but no active LAN or Tailscale IPv4 address was found."
            } else {
                summary = "Screen Sharing is not listening on port \(validPort). Enable Screen Sharing in System Settings → General → Sharing."
            }
            return VNCReadinessStatus(
                screenSharingListening: listening,
                port: validPort,
                endpoints: endpoints,
                preferredURL: preferred,
                summary: summary
            )
        }.value
    }

    @MainActor
    @discardableResult
    static func openScreenSharingSettings() -> Bool {
        SystemControl.openScreenSharingSettings()
    }
}
