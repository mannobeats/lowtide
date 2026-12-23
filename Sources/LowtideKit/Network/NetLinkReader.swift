import Foundation
import SystemConfiguration

/// How this Mac reaches the internet, from the system's own network state
/// (no child processes), and a signal when it changes.
public enum NetLinkReader {
    static let globalIPv4 = "State:/Network/Global/IPv4"
    static let globalIPv6 = "State:/Network/Global/IPv6"
    static let globalDNS = "State:/Network/Global/DNS"

    public static func read() -> NetLink {
        guard let store = SCDynamicStoreCreate(nil, "Lowtide" as CFString, nil, nil) else { return NetLink() }
        func value(_ key: String) -> [String: Any]? { SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] }
        let route = value(globalIPv4) ?? value(globalIPv6)
        let interface = route?["PrimaryInterface"] as? String
        let addresses = interface.flatMap { value("State:/Network/Interface/\($0)/IPv4") ?? value("State:/Network/Interface/\($0)/IPv6") }
        return link(route: route, addresses: addresses, dns: value(globalDNS))
    }

    static func link(route: [String: Any]?, addresses: [String: Any]?, dns: [String: Any]?) -> NetLink {
        let interface = route?["PrimaryInterface"] as? String
        return NetLink(interface: interface, ip: (addresses?["Addresses"] as? [String])?.first, gateway: route?["Router"] as? String,
                       dns: (dns?["ServerAddresses"] as? [String])?.first,
                       vpn: interface.map { $0.hasPrefix("utun") || $0.hasPrefix("ipsec") } ?? false)
    }

    /// Yields when the route, an address or the DNS servers change.
    public static func changes() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let box = Unmanaged.passRetained(Box(continuation))
            var context = SCDynamicStoreContext(version: 0, info: box.toOpaque(), retain: nil, release: nil, copyDescription: nil)
            let store = SCDynamicStoreCreate(nil, "Lowtide" as CFString, { _, _, info in
                guard let info else { return }
                Unmanaged<Box>.fromOpaque(info).takeUnretainedValue().continuation.yield()
            }, &context)
            guard let store else {
                box.release()
                return continuation.finish()
            }
            SCDynamicStoreSetNotificationKeys(store, [globalIPv4, globalIPv6, globalDNS] as CFArray,
                                              ["State:/Network/Interface/[^/]+/IPv4"] as CFArray)
            let queue = DispatchQueue(label: "dev.lowtide.network.link", qos: .utility)
            SCDynamicStoreSetDispatchQueue(store, queue)
            nonisolated(unsafe) let watched = store
            continuation.onTermination = { _ in
                // On its queue, so no callback is running when the box goes.
                queue.async {
                    SCDynamicStoreSetDispatchQueue(watched, nil)
                    box.release()
                }
            }
        }
    }

    private final class Box: Sendable {
        let continuation: AsyncStream<Void>.Continuation
        init(_ continuation: AsyncStream<Void>.Continuation) { self.continuation = continuation }
    }
}
