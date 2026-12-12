import Foundation
import Darwin

final class SSDP {
    struct Interface: Equatable {
        let index: UInt32
        let ip: String
        let address: UInt32
        let mask: UInt32
    }
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var timer: Timer?
    private var interfaces: [Interface] = []
    private var port: UInt16 = 0
    private var uuid = ""
    private var ticks = 0
    var onFailure: ((String) -> Void)?
    var targets: [String] { [uuid, "upnp:rootdevice", "urn:schemas-upnp-org:device:MediaRenderer:1"] + ["AVTransport", "RenderingControl", "ConnectionManager"].map { "urn:schemas-upnp-org:service:\($0):1" } }
    static func addresses() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var result: [Interface] = []
        var lan: [Interface] = []
        var item = list
        while let entry = item {
            defer { item = entry.pointee.ifa_next }
            let v = entry.pointee
            guard let address = v.ifa_addr, let mask = v.ifa_netmask, address.pointee.sa_family == UInt8(AF_INET),
                  v.ifa_flags & UInt32(IFF_UP | IFF_MULTICAST) == UInt32(IFF_UP | IFF_MULTICAST), v.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let ip = UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            let netmask = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            var copy = ip
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &copy, &text, socklen_t(text.count)) != nil else { continue }
            let interface = Interface(index: if_nametoindex(v.ifa_name), ip: String(cString: text), address: ip.s_addr, mask: netmask.s_addr)
            result.append(interface)
            let name = String(cString: v.ifa_name).lowercased()
            let virtual = v.ifa_flags & UInt32(IFF_POINTOPOINT) != 0 ||
                ["utun", "tun", "tap", "ppp", "ipsec", "awdl", "llw", "vmnet", "vmenet", "bridge"].contains(where: name.hasPrefix)
            if !virtual { lan.append(interface) }
        }
        // Like LeanCast, prefer reachable physical LANs over VPN/virtual adapters.
        return (lan.isEmpty ? result : lan).sorted { $0.ip < $1.ip }
    }
    func start(port: UInt16, identifier: String) throws {
        self.port = port; uuid = "uuid:" + identifier.lowercased()
        try openSocket()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.ticks += 1
            if Self.addresses() != self.interfaces || self.fd < 0 {
                self.closeSocket()
                do { try self.openSocket() } catch { self.onFailure?(L("DLNA 网络暂不可用")) }
            } else if self.ticks % 12 == 0 { self.announce(alive: true) }
        }
    }
    func stop() { timer?.invalidate(); timer = nil; closeSocket() }
    private func openSocket() throws {
        let socketFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFD >= 0 else { throw SaveFailure(L("无法创建 DLNA 发现服务")) }
        var yes: Int32 = 1
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        setsockopt(socketFD, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_port = UInt16(1900).bigEndian
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard result == 0 else { Darwin.close(socketFD); throw SaveFailure(L("无法监听 DLNA 发现端口 1900")) }
        _ = fcntl(socketFD, F_SETFL, O_NONBLOCK)
        fd = socketFD; interfaces = Self.addresses()
        DebugLog.shared.log("ssdp", "interfaces", ["addresses": interfaces.map(\.ip).joined(separator: ",")])
        for interface in interfaces {
            var membership = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr("239.255.255.250")), imr_interface: in_addr(s_addr: interface.address))
            setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout.size(ofValue: membership)))
        }
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setEventHandler { [weak self] in self?.receive() }
        reader.setCancelHandler { Darwin.close(socketFD) }
        source = reader; reader.resume(); announce(alive: true)
    }
    private func closeSocket() { if fd >= 0 { announce(alive: false) }; source?.cancel(); source = nil; fd = -1 }
    private func usn(_ target: String) -> String { target == uuid ? uuid : uuid + "::" + target }
    private func location(_ ip: String) -> String { "http://\(ip):\(port)/description.xml" }
    private func send(_ text: String, to destination: sockaddr_in, interface: Interface) {
        guard fd >= 0 else { return }
        // IP_MULTICAST_IF alone does not scope unicast discovery replies.
        var bound = interface.index
        guard setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &bound, socklen_t(MemoryLayout.size(ofValue: bound))) == 0 else { return }
        defer { var any: UInt32 = 0; setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &any, socklen_t(MemoryLayout.size(ofValue: any))) }
        var local = in_addr(s_addr: interface.address)
        setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &local, socklen_t(MemoryLayout.size(ofValue: local)))
        var address = destination
        let data = Data(text.utf8)
        data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = sendto(fd, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
    }
    func announce(alive: Bool) {
        var destination = sockaddr_in(); destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = UInt16(1900).bigEndian; destination.sin_addr.s_addr = inet_addr("239.255.255.250")
        for interface in interfaces { for target in targets {
            let extra = alive ? "CACHE-CONTROL: max-age=180\r\nLOCATION: \(location(interface.ip))\r\nSERVER: macOS/13 UPnP/1.0 AirSreen/0.1\r\n" : ""
            send("NOTIFY * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nNT: \(target)\r\nNTS: ssdp:\(alive ? "alive" : "byebye")\r\nUSN: \(usn(target))\r\n\(extra)\r\n", to: destination, interface: interface)
        } }
    }
    private func receive() {
        var buffer = [UInt8](repeating: 0, count: 8192)
        var peer = sockaddr_in(); var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = withUnsafeMutablePointer(to: &peer) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buffer, buffer.count, 0, $0, &length) } }
        guard count > 0 else { return }
        let lines = String(decoding: buffer.prefix(count), as: UTF8.self).components(separatedBy: "\r\n")
        guard lines.first == "M-SEARCH * HTTP/1.1" else { return }
        DebugLog.shared.log("ssdp", "M-SEARCH", ["request": String(decoding: buffer.prefix(count), as: UTF8.self)])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() { if let colon = line.firstIndex(of: ":") { headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces) } }
        guard headers["man"]?.lowercased() == "\"ssdp:discover\"", let st = headers["st"], let mx = Int(headers["mx"] ?? ""), mx > 0 else { return }
        guard let interface = interfaces.first(where: { ($0.address & $0.mask) == (peer.sin_addr.s_addr & $0.mask) }) else { return }
        for target in targets where st == "ssdp:all" || st == target {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double.random(in: 0...Double(min(mx, 3)))) { [weak self] in
                guard let self = self, self.interfaces.contains(interface) else { return }
                self.send("HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=180\r\nEXT:\r\nLOCATION: \(self.location(interface.ip))\r\nSERVER: macOS/13 UPnP/1.0 AirSreen/0.1\r\nST: \(target)\r\nUSN: \(self.usn(target))\r\n\r\n", to: peer, interface: interface)
            }
        }
    }
}
