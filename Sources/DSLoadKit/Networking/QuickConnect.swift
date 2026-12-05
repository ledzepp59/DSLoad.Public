import Foundation

/// Résolution d'un identifiant QuickConnect (ex. « monnas ») en adresses joignables,
/// via le service de Synology (`global.quickconnect.to/Serv.php`, commande `get_server_info`).
///
/// Les adresses obtenues sont essayées par `NASConnection` comme les autres : adresses du
/// réseau local, alias `*.direct.quickconnect.to` (certificat valide signé pour Synology),
/// IP publique, DDNS, puis relais QuickConnect en dernier recours.
public enum QuickConnect {
    public static let serviceURL = URL(string: "https://global.quickconnect.to/Serv.php")!

    struct ServerInfo: Decodable {
        struct Env: Decodable { var relay_region: String? }
        struct Server: Decodable {
            struct Interface: Decodable { var ip: String? }
            struct External: Decodable { var ip: String? }
            var ddns: String?
            var fqdn: String?
            var interface: [Interface]?
            var external: External?
        }
        struct Service: Decodable {
            var port: Int?
            var ext_port: Int?
            var relay_ip: String?
            var relay_port: Int?
        }
        struct SmartDNS: Decodable {
            var host: String?
            var lan: [String]?
            var external: String?
        }

        var errno: Int?
        var id: String?
        var env: Env?
        var server: Server?
        var service: Service?
        var smartdns: SmartDNS?
        var sites: [String]?
    }

    static func requestBody(for id: String, command: String = "get_server_info") -> Data {
        let commands: [[String: Any]] = ["dsm_portal_https", "dsm_portal"].map { portal in
            [
                "version": 1, "command": command, "stop_when_error": false, "stop_when_success": command == "request_tunnel",
                "id": portal, "serverID": id, "is_gofile": false, "path": "",
            ]
        }
        return (try? JSONSerialization.data(withJSONObject: commands)) ?? Data()
    }

    /// Interroge le service QuickConnect et renvoie les adresses candidates, dans l'ordre d'essai.
    public static func resolve(id: String, transport: any HTTPTransport) async throws -> [NASEndpoint] {
        var url = serviceURL
        for _ in 0..<2 {
            let request = HTTPRequest(method: .post, url: url, headers: ["Content-Type": "application/json"],
                                      body: requestBody(for: id), timeout: 10)
            let response = try await transport.send(request)
            guard (200..<300).contains(response.statusCode) else { throw TransportError.httpStatus(response.statusCode) }
            let infos = try JSONDecoder().decode([ServerInfo].self, from: response.body)
            let endpoints = candidates(from: infos, id: id)
            if !endpoints.isEmpty {
                // Relais pas encore ouvert : on demande à Synology de l'ouvrir, pour que
                // l'adresse relais (essayée en dernier) réponde quand l'accès direct échoue.
                if infos.contains(where: { $0.env?.relay_region != nil && $0.service != nil && $0.service?.relay_ip == nil }) {
                    let tunnel = HTTPRequest(method: .post, url: url, headers: ["Content-Type": "application/json"],
                                             body: requestBody(for: id, command: "request_tunnel"), timeout: 10)
                    _ = try? await transport.send(tunnel)
                }
                return endpoints
            }
            // Le service peut rediriger vers un serveur régional.
            guard let site = infos.compactMap(\.sites).first?.first, let redirected = URL(string: "https://\(site)/Serv.php") else { break }
            url = redirected
        }
        throw TransportError.unreachable("identifiant inconnu, ou QuickConnect désactivé dans DSM (Panneau de configuration → Accès externe)")
    }

    static func candidates(from infos: [ServerInfo], id: String) -> [NASEndpoint] {
        // On privilégie la réponse HTTPS (dsm_portal_https), sinon la première valide.
        let valid = infos.filter { ($0.errno ?? 0) == 0 && $0.server != nil }
        guard let info = valid.first(where: { $0.id == "dsm_portal_https" }) ?? valid.first else { return [] }
        let https = info.id != "dsm_portal"
        let port = info.service?.port ?? (https ? 5001 : 5000)
        let externalPort = info.service?.ext_port.flatMap { $0 > 0 ? $0 : nil } ?? port

        var result: [NASEndpoint] = []
        func add(_ kind: NASEndpoint.Kind, _ host: String?, _ port: Int, https: Bool) {
            guard let host, !host.isEmpty, host != "NULL", host != "0.0.0.0" else { return }
            guard !result.contains(where: { $0.host == host && $0.port == port }) else { return }
            result.append(NASEndpoint(kind: kind, host: host, port: port, useHTTPS: https))
        }

        // 1. Réseau local : alias smartdns (certificat valide) puis IP brutes.
        for host in info.smartdns?.lan ?? [] { add(.local, host, port, https: https) }
        for interface in info.server?.interface ?? [] { add(.local, interface.ip, port, https: https) }
        // 2. Internet direct (nécessite une redirection de port sur la box).
        add(.remote, info.smartdns?.host, externalPort, https: https)
        add(.remote, info.server?.ddns, externalPort, https: https)
        add(.remote, info.server?.fqdn, externalPort, https: https)
        add(.remote, info.server?.external?.ip, externalPort, https: https)
        // 3. Relais QuickConnect (fonctionne sans redirection de port, débit limité).
        if let region = info.env?.relay_region, !region.isEmpty {
            add(.remote, "\(id.lowercased()).\(region).quickconnect.to", 443, https: true)
        }
        return result
    }
}
