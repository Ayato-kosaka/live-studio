#if canImport(Darwin)
import Darwin

/// 同じ回線の機器から見える、この端末の IPv4 の住所。Wi-Fi と、テザリングの親になっているときの住所。
enum NetworkAddresses {
    static func local() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found: [(name: String, address: String)] = []
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let entry = entry?.pointee, let address = entry.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let flags = Int32(bitPattern: entry.ifa_flags)
            let name = String(cString: entry.ifa_name)
            // 携帯回線（pdp_ip）と VPN（utun）は、カメラから届かない。
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            // 住所をもらえていない回線。
            if !text.hasPrefix("169.254.") { found.append((name, text)) }
        }
        return found.sorted { $0.name < $1.name }.map(\.address)
    }
}
#endif
