import Foundation
import Network
import Observation

struct NetworkEndpointInfo: Equatable {
    let interfaceName: String
    let label: String
    let ipAddress: String
    let isHotspot: Bool
}

@Observable
final class NetworkMonitor {
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.personal.canondrop.networkmonitor")

    var hotspotIP: String?
    var wifiIP: String?
    var allEndpoints: [NetworkEndpointInfo] = []
    var isConnectedToWiFi: Bool = false
    var isConnectedToCellular: Bool = false
    var hasInternet: Bool = false

    var preferredIP: String {
        hotspotIP ?? wifiIP ?? "172.20.10.1"
    }

    var onNetworkChanged: (() -> Void)?

    func start() {
        refreshInterfaces()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let satisfied = (path.status == .satisfied)
            let wifiActive = satisfied && path.usesInterfaceType(.wifi)
            let cellularActive = satisfied && path.usesInterfaceType(.cellular)
            DispatchQueue.main.async {
                self.hasInternet = satisfied
                self.isConnectedToWiFi = wifiActive
                self.isConnectedToCellular = cellularActive
                self.refreshInterfaces()
                self.onNetworkChanged?()
            }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        monitor.cancel()
    }

    func refreshInterfaces() {
        let endpoints = Self.queryIPv4Interfaces()
        self.allEndpoints = endpoints
        self.hotspotIP = endpoints.first(where: { $0.isHotspot })?.ipAddress
        self.wifiIP = endpoints.first(where: { !$0.isHotspot && $0.interfaceName == "en0" })?.ipAddress
            ?? endpoints.first(where: { !$0.isHotspot })?.ipAddress
    }

    /// Resolves the best local IPv4 address matching a peer's IP (used for PASV fallback).
    func bestLocalIP(forRemoteIP remoteIP: String?) -> String {
        let endpoints = Self.queryIPv4Interfaces()
        if let remoteIP {
            // Exact /24 prefix match first (e.g. 172.20.10.x -> 172.20.10.1)
            let remotePrefix = remoteIP.split(separator: ".").prefix(3).joined(separator: ".")
            if let match = endpoints.first(where: {
                $0.ipAddress.split(separator: ".").prefix(3).joined(separator: ".") == remotePrefix
            }) {
                return match.ipAddress
            }
        }
        return endpoints.first(where: { $0.isHotspot })?.ipAddress
            ?? endpoints.first(where: { $0.interfaceName == "en0" })?.ipAddress
            ?? endpoints.first?.ipAddress
            ?? "172.20.10.1"
    }

    static func queryIPv4Interfaces() -> [NetworkEndpointInfo] {
        var result: [NetworkEndpointInfo] = []
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return result
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = String(cString: hostBuffer)
                    // Filter out cellular pdp_ip and link-local 169.254.x.x
                    if !name.hasPrefix("pdp_ip") && !name.hasPrefix("utun") && !ip.hasPrefix("169.254.") {
                        let isHotspot = name.hasPrefix("bridge") || ip.hasPrefix("172.20.10.")
                        let label: String
                        if isHotspot {
                            label = "Acesso Pessoal (Hotspot)"
                        } else if name == "en0" {
                            label = "Wi-Fi Local"
                        } else {
                            label = "Rede (\(name))"
                        }
                        result.append(NetworkEndpointInfo(
                            interfaceName: name,
                            label: label,
                            ipAddress: ip,
                            isHotspot: isHotspot
                        ))
                    }
                }
            }
            ptr = interface.ifa_next
        }

        // Sort hotspot first, then en0, then others
        return result.sorted { lhs, rhs in
            if lhs.isHotspot != rhs.isHotspot { return lhs.isHotspot }
            if lhs.interfaceName == "en0" && rhs.interfaceName != "en0" { return true }
            return lhs.interfaceName < rhs.interfaceName
        }
    }
}
