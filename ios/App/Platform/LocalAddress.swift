import Foundation

/// この端末が Wi-Fi・有線・テザリングで持つアドレス。携帯回線と VPN のものは出さない。
enum LocalAddress {
    /// 短く、どの機器でも通る IPv4 だけを返す。無ければ nil。
    static func current() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [(name: String, address: String)] = []
        for item in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let one = item?.pointee, let address = one.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  one.ifa_flags & UInt32(IFF_UP) != 0, one.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0
            else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let value = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            // 住所をもらえなかったときの、つながらないアドレス。
            if !value.hasPrefix("169.254.") { found.append((String(cString: one.ifa_name), value)) }
        }
        // en0 が Wi-Fi、bridge がテザリング、ほかの en が有線。
        return ["en0", "bridge", "en"].lazy.compactMap { kind in found.first { $0.name.hasPrefix(kind) }?.address }.first
    }
}
