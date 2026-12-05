import Foundation
#if canImport(Network)
import Network
#endif

/// Type de réseau actuel. En 4G/5G, une adresse du réseau local (192.168.x.x, nas.local…)
/// ne peut pas répondre : inutile de l'essayer, on passe directement aux adresses distantes.
public enum NetworkPath {
    #if canImport(Network)
    nonisolated(unsafe) private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "DSLoad.network-path"))
        return monitor
    }()
    #endif

    /// `false` seulement si l'appareil est connecté, mais ni en Wi-Fi ni en Ethernet.
    public static var canReachLocalNetwork: Bool {
        #if canImport(Network)
        let path = monitor.currentPath
        guard path.status == .satisfied else { return true }
        // (« other » est exclu : en 4G/5G, iOS ajoute des interfaces virtuelles, VPN, relais privé…)
        return path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
        #else
        return true
        #endif
    }

    /// Démarre la surveillance tôt, pour que le premier relevé connaisse déjà le réseau.
    public static func start() {
        #if canImport(Network)
        _ = monitor
        #endif
    }
}
