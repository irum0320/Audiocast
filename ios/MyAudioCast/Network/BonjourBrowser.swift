import Combine
import Darwin
import Foundation

/// Discovers MyAudioCast PC senders on the local Wi-Fi network via Bonjour (_myaudiocast._tcp).
final class BonjourBrowser: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    @Published var devices: [DiscoveredPC] = []

    private var browser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []

    func startBrowsing() {
        stopBrowsing()
        let b = NetServiceBrowser()
        b.delegate = self
        b.searchForServices(ofType: "_myaudiocast._tcp.", inDomain: "local.")
        browser = b
    }

    func stopBrowsing() {
        browser?.stop()
        browser = nil
        resolvingServices.forEach { $0.stop() }
        resolvingServices.removeAll()
    }

    func refresh() {
        DispatchQueue.main.async {
            self.devices.removeAll()
        }
        startBrowsing()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        resolvingServices.append(service)
        service.resolve(withTimeout: 5.0)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        DispatchQueue.main.async {
            self.devices.removeAll { $0.name == service.name }
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender.port > 0, let host = extractIPv4(from: sender.addresses ?? []) else { return }
        let entry = DiscoveredPC(
            id: "\(sender.name)-\(host):\(sender.port)",
            name: sender.name,
            host: host,
            port: sender.port
        )
        DispatchQueue.main.async {
            self.devices.removeAll { $0.host == host && $0.port == sender.port }
            self.devices.append(entry)
        }
    }

    private func extractIPv4(from addresses: [Data]) -> String? {
        for addrData in addresses {
            var ipStr: String?
            addrData.withUnsafeBytes { raw in
                guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return }
                if sa.pointee.sa_family == sa_family_t(AF_INET),
                   raw.count >= MemoryLayout<sockaddr_in>.size,
                   let base = raw.baseAddress
                {
                    var addrIn = sockaddr_in()
                    memcpy(&addrIn, base, MemoryLayout<sockaddr_in>.size)
                    var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &addrIn.sin_addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil {
                        ipStr = String(cString: buf)
                    }
                }
            }
            if let ipStr = ipStr {
                return ipStr
            }
        }
        return nil
    }
}
