import Darwin

/// 一个 IPv4 地址属于哪类网络。决定它能不能作为二维码里的“本机地址”。
public enum AddressKind: String, Sendable, Codable, Hashable {
    /// 局域网私有地址（10/8、172.16/12、192.168/16），在物理网卡上
    case lan
    /// Tailscale 等使用的 CGNAT 地址（100.64/10）
    case tailscale
    /// 其他 VPN 隧道网卡（utun、ipsec、ppp 等）上的地址
    case vpn
    /// Surge / Clash 增强模式的虚拟网卡（198.18/15），其他设备访问不到
    case virtualTUN
    case loopback
    case linkLocal
    case other
}

public struct InterfaceAddress: Sendable, Codable, Hashable {
    public let name: String
    public let address: String
    public let kind: AddressKind

    public init(name: String, address: String) {
        self.name = name
        self.address = address
        self.kind = Self.classify(name: name, address: address)
    }

    /// 能否让其他设备通过这个地址连到本机。
    public var isReachableFromOtherDevices: Bool {
        switch kind {
        case .lan, .tailscale, .vpn: true
        case .virtualTUN, .loopback, .linkLocal, .other: false
        }
    }

    static func octets(_ ip: String) -> [Int]? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 4 else { return nil }
        let values = parts.compactMap { $0 }
        guard values.count == 4, values.allSatisfy({ (0...255).contains($0) }) else { return nil }
        return values
    }

    public static func classify(name: String, address: String) -> AddressKind {
        guard let o = octets(address) else { return .other }
        if name.hasPrefix("lo") || o[0] == 127 { return .loopback }
        if o[0] == 169 && o[1] == 254 { return .linkLocal }
        if o[0] == 198 && (o[1] == 18 || o[1] == 19) { return .virtualTUN }
        if o[0] == 100 && (64...127).contains(o[1]) { return .tailscale }
        let tunnelPrefixes = ["utun", "ipsec", "ppp", "gif", "stf", "tun", "tap"]
        if tunnelPrefixes.contains(where: { name.hasPrefix($0) }) { return .vpn }
        let isPrivate = o[0] == 10
            || (o[0] == 172 && (16...31).contains(o[1]))
            || (o[0] == 192 && o[1] == 168)
        return isPrivate ? .lan : .other
    }
}

public enum NetworkInterfaces {
    /// 读取本机所有已启用网卡上的 IPv4 地址。
    public static func current() -> [InterfaceAddress] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }

        var result: [InterfaceAddress] = []
        var seen = Set<String>()
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = pointer.pointee
            guard let sa = ifa.ifa_addr, sa.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            let flags = Int32(ifa.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0 else { continue }

            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let converted = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin -> Bool in
                var raw = sin.pointee.sin_addr
                return inet_ntop(AF_INET, &raw, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil
            }
            guard converted else { continue }
            let address = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            let name = String(cString: ifa.ifa_name)
            guard seen.insert("\(name)|\(address)").inserted else { continue }
            result.append(InterfaceAddress(name: name, address: address))
        }
        return result
    }

    /// 默认用哪个地址生成二维码：优先 en* 上的局域网地址，其次任意局域网地址，再次 Tailscale。
    /// 不按默认路由选，因为 Surge 增强模式下默认路由在虚拟网卡上。
    public static func preferred(from list: [InterfaceAddress]) -> InterfaceAddress? {
        list.first { $0.kind == .lan && $0.name.hasPrefix("en") }
            ?? list.first { $0.kind == .lan }
            ?? list.first { $0.kind == .tailscale }
    }
}
