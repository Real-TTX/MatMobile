import CResolv
import Foundation

/// The network's DNS servers asked directly (`CResolv`, libresolv: plain UDP to the servers of the system's configuration, with its search
/// domains) – for a name the system's resolver did not find. On iOS every name under ".local" goes only to multicast DNS, so with a router's
/// search domain "Schmoldt.local" the system never asks the router for "pc-terminal.schmoldt.local", which the router knows (11.12.2026: the IP
/// worked, "pc-terminal" and "PC-Terminal.local" did not, Microsoft's RDP client found it). docs/MATGATE.md › 2.
public enum UnicastDNS {
    public struct Answer: Sendable {
        /// The first IPv4 address, nil when no server knew the name.
        public let address: String?
        /// The DNS servers of the system's configuration that were asked (empty: none known).
        public let servers: [String]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _lastServers: [String] = []

    /// The servers of the last lookup – for a message that says what was asked.
    public static var lastServers: [String] { lock.withLock { _lastServers } }

    /// Looks `name` up at the network's DNS servers (a bare name with the search domains), off the caller's thread: libresolv blocks.
    public static func ipv4(for name: String) async -> Answer {
        let answer: Answer = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var address = [CChar](repeating: 0, count: 64)
                var servers = [CChar](repeating: 0, count: 512)
                let result = matgate_unicast_ipv4(name, &address, Int32(address.count), &servers, Int32(servers.count))
                let list = String(cString: servers).split(separator: ",").map(String.init)
                continuation.resume(returning: Answer(address: result == 1 ? String(cString: address) : nil, servers: list))
            }
        }
        lock.withLock { _lastServers = answer.servers }
        return answer
    }
}
