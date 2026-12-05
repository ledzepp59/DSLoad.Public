import Foundation

/// Une adresse par laquelle joindre DSM.
public struct NASEndpoint: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case local, remote
    }

    public var id: UUID
    public var kind: Kind
    public var host: String
    public var port: Int
    public var useHTTPS: Bool

    public init(id: UUID = UUID(), kind: Kind, host: String, port: Int? = nil, useHTTPS: Bool = true) {
        self.id = id
        self.kind = kind
        self.host = host
        self.useHTTPS = useHTTPS
        self.port = port ?? (useHTTPS ? 5001 : 5000)
    }

    /// Analyse une saisie libre : `192.168.1.10`, `nas.local:5000`, `https://monnas.synology.me:5001`…
    /// Sans schéma, HTTPS est supposé, sauf sur le port 5000.
    public init?(parsing input: String, kind: Kind) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        var https: Bool?
        if text.lowercased().hasPrefix("https://") { https = true; text.removeFirst(8) }
        else if text.lowercased().hasPrefix("http://") { https = false; text.removeFirst(7) }
        if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }

        var host = text
        var port: Int?
        if let colon = text.lastIndex(of: ":"), !text.hasSuffix("]") {
            guard let parsed = Int(text[text.index(after: colon)...]), (1...65535).contains(parsed) else { return nil }
            port = parsed
            host = String(text[..<colon])
        }
        guard !host.isEmpty, !host.contains(" ") else { return nil }
        let useHTTPS = https ?? (port != 5000)
        self.init(kind: kind, host: host, port: port, useHTTPS: useHTTPS)
    }

    public var baseURL: URL? {
        var components = URLComponents()
        components.scheme = useHTTPS ? "https" : "http"
        components.host = host
        components.port = port
        return components.url
    }

    public var displayString: String { "\(useHTTPS ? "https" : "http")://\(host):\(port)" }
}

/// Configuration non secrète d'un NAS (sérialisée en JSON). Mot de passe, jeton
/// d'appareil et graine TOTP sont dans le Trousseau (voir `SecretKey`).
public struct NASConfiguration: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var account: String
    /// Ordre de préférence : les adresses locales d'abord, puis les distantes.
    public var endpoints: [NASEndpoint]
    /// Dossier partagé de destination, sans « / » initial (ex. `Téléchargements/1fichier`).
    /// Vide : dossier par défaut de Download Station.
    public var defaultDestination: String
    /// Empreintes SHA-256 de certificats auto-signés explicitement approuvés.
    public var trustedCertificateSHA256: [String]
    /// La graine TOTP est enregistrée : les codes OTP sont générés automatiquement.
    public var generatesOTP: Bool
    /// Identifiant QuickConnect facultatif (ex. « monnas ») : ajoute automatiquement les
    /// adresses fournies par Synology (réseau local, accès direct, relais).
    public var quickConnectID: String?

    public init(
        id: UUID = UUID(),
        name: String,
        account: String,
        endpoints: [NASEndpoint],
        defaultDestination: String = "",
        trustedCertificateSHA256: [String] = [],
        generatesOTP: Bool = false,
        quickConnectID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.account = account
        self.endpoints = endpoints
        self.defaultDestination = defaultDestination
        self.trustedCertificateSHA256 = trustedCertificateSHA256
        self.generatesOTP = generatesOTP
        self.quickConnectID = quickConnectID
    }

    /// Les adresses dans l'ordre où les essayer.
    public var orderedEndpoints: [NASEndpoint] {
        endpoints.filter { $0.kind == .local } + endpoints.filter { $0.kind == .remote }
    }

    /// Normalise un chemin de destination saisi par l'utilisateur.
    public static func normalizeDestination(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }
}
