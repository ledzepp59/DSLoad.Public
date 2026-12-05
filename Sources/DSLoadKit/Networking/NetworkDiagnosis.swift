import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Traduit les erreurs réseau en causes compréhensibles, avec la piste de solution.
public enum NetworkDiagnosis {
    /// Adresse du réseau local (IP privée ou nom en .local) ?
    public static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        if host.hasSuffix(".local") || !host.contains(".") { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (10, _), (192, 168), (169, 254), (127, _): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    public static func explain(_ error: URLError, url: URL) -> String {
        let host = url.host ?? "?"
        let port = url.port ?? (url.scheme == "https" ? 443 : 80)
        let https = url.scheme == "https"
        switch error.code {
        case .cannotConnectToHost:
            return https
                ? "connexion refusée sur le port \(port) : HTTPS n'est peut-être pas activé dans DSM, ou le port est différent (essayez http:// et le port 5000)"
                : "connexion refusée sur le port \(port) : vérifiez le port de DSM (5000 en HTTP, 5001 en HTTPS)"
        case .cannotFindHost, .dnsLookupFailed:
            return "nom « \(host) » introuvable : vérifiez l'adresse (ou votre connexion Internet pour une adresse distante)"
        case .notConnectedToInternet:
            guard isLocal(host) else { return "pas de connexion Internet" }
            guard NetworkPath.canReachLocalNetwork else { return "adresse du réseau local, injoignable hors du Wi-Fi de la maison" }
            #if os(macOS)
            return "macOS bloque l'accès au réseau local : Réglages Système → Confidentialité et sécurité → Réseau local → activer DSLoad"
            #else
            return "iOS bloque l'accès au réseau local : Réglages → Confidentialité et sécurité → Réseau local → activer DSLoad"
            #endif
        case .networkConnectionLost:
            return "connexion interrompue par le NAS ou le réseau"
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
             .serverCertificateHasUnknownRoot, .serverCertificateUntrusted, .clientCertificateRejected:
            return "la connexion sécurisée (HTTPS) a échoué : essayez http:// et le port 5000, ou vérifiez le certificat dans DSM"
        case .appTransportSecurityRequiresSecureConnection:
            return "macOS refuse le HTTP non chiffré vers cette adresse : utilisez https:// (port 5001)"
        case .badServerResponse, .cannotParseResponse:
            return "réponse incompréhensible : ce n'est probablement pas DSM à cette adresse (vérifiez le port)"
        case .badURL, .unsupportedURL:
            return "adresse invalide"
        default:
            return "\(error.localizedDescription) (code \(error.code.rawValue))"
        }
    }

    /// Cause d'échec d'une adresse, quelle que soit l'erreur.
    public static func explain(_ error: Error, endpoint: NASEndpoint) -> String {
        switch error {
        case TransportError.timedOut:
            return NetworkDiagnosis.isLocal(endpoint.host)
                ? "pas de réponse : NAS éteint, mauvaise adresse IP, pas sur le réseau local, ou accès au réseau local refusé à DSLoad (Réglages Système → Confidentialité et sécurité → Réseau local)"
                : "pas de réponse : redirection de port absente sur la box, ou NAS éteint"
        case let TransportError.unreachable(message):
            return message
        case let TransportError.httpStatus(code):
            return code == 404
                ? "pas de DSM à cette adresse (HTTP 404) : vérifiez le port"
                : "le serveur répond avec l'erreur HTTP \(code)"
        case let TransportError.untrustedCertificate(host, _):
            return "certificat de \(host) non approuvé (bandeau « Examiner… »)"
        case SynologyError.invalidResponse:
            return "ce n'est pas DSM qui répond à cette adresse (vérifiez le port)"
        default:
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
