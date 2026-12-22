#if os(macOS)
import ClickboardKit
import Darwin
import Foundation

/// This Mac's connections to the network, and whether it wakes for them.
enum NetworkInterfaces {
    /// The active Wi-Fi and Ethernet interfaces that have an IPv4 address.
    static func current() -> [WakeDetails.Interface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var hosts: [String: String] = [:], hardwareAddresses: [String: String] = [:]
        for entry in sequence(first: first, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en"), let address = entry.ifa_addr, entry.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING) else { continue }
            switch Int32(address.pointee.sa_family) {
            case AF_INET:
                var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
                let host = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                // An address that starts like this was made up because there is no network.
                if !host.hasPrefix("169.254.") { hosts[name] = host }
            case AF_LINK:
                address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link in
                    guard link.pointee.sdl_alen == 6, let start = MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data) else { return }
                    let bytes = UnsafeRawPointer(link) + start + Int(link.pointee.sdl_nlen)
                    hardwareAddresses[name] = (0..<6)
                        .map { String(format: "%02x", bytes.load(fromByteOffset: $0, as: UInt8.self)) }
                        .joined(separator: ":")
                }
            default:
                break
            }
        }
        return hosts.keys.sorted().compactMap { name in
            hardwareAddresses[name].map { WakeDetails.Interface(hardwareAddress: $0, host: hosts[name]!) }
        }
    }

    /// Whether "Wake for network access" is on for the power source that the Mac uses now, or `nil` if
    /// that can't be read.
    @concurrent static func wakesForNetwork() async -> Bool? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        process.standardOutput = output
        guard (try? process.run()) != nil, let data = try? output.fileHandleForReading.readToEnd() else { return nil }
        return wakesForNetwork(settings: String(decoding: data, as: UTF8.self))
    }

    /// Finds the setting in what `pmset -g` prints, where it is called `womp`.
    static func wakesForNetwork(settings: String) -> Bool? {
        for line in settings.split(separator: "\n") {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.first == "womp", words.count > 1 { return words[1] != "0" }
        }
        return nil
    }
}
#endif
