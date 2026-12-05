import Foundation

/// Encodage `application/x-www-form-urlencoded` strict (RFC 3986 : seuls les caractères
/// non réservés restent en clair), utilisé pour les appels à l'API Synology.
public enum FormEncoding {
    private static let unreserved: CharacterSet = {
        var set = CharacterSet()
        set.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return set
    }()

    public static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value
    }

    /// Les paires gardent leur ordre, ce qui rend les requêtes déterministes (et testables).
    public static func encode(_ parameters: [(String, String)]) -> String {
        parameters.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }
}
