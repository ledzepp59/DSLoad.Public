import Foundation

/// Nom et taille d'un lien direct, lus dans les en-têtes HTTP (requête HEAD, sans téléchargement).
public enum LinkProbe {
    public struct Result: Equatable, Sendable {
        public var fileName: String?
        public var size: Int64?
    }

    public static func probe(_ url: URL, transport: any HTTPTransport) async -> Result? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              !LinkExtractor.isOneFichier(url) else { return nil }
        guard let response = try? await transport.send(HTTPRequest(method: .head, url: url, timeout: 8)),
              (200..<300).contains(response.statusCode) else {
            return fallback(url)
        }
        return parse(headers: response.headers, url: url)
    }

    static func parse(headers: [String: String], url: URL) -> Result {
        let type = headers["content-type"]?.lowercased() ?? ""
        // Page d'hébergeur (HTML) : ni le nom ni la taille ne sont ceux du fichier.
        if type.hasPrefix("text/html") { return Result(fileName: nil, size: nil) }
        let size = headers["content-length"].flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) }.flatMap { $0 > 0 ? $0 : nil }
        let name = headers["content-disposition"].flatMap(fileName(fromDisposition:)) ?? fallback(url)?.fileName
        return Result(fileName: name, size: size)
    }

    public static func fallback(_ url: URL) -> Result? {
        let last = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        guard last.contains("."), last != "/" else { return nil }
        return Result(fileName: last, size: nil)
    }

    /// `attachment; filename*=UTF-8''Film%202024.mkv` ou `attachment; filename="Film 2024.mkv"`.
    static func fileName(fromDisposition value: String) -> String? {
        let parts = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        if let star = parts.first(where: { $0.lowercased().hasPrefix("filename*=") }) {
            let raw = star.dropFirst("filename*=".count)
            let encoded = raw.components(separatedBy: "''").last ?? String(raw)
            if let decoded = encoded.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).removingPercentEncoding, !decoded.isEmpty {
                return decoded
            }
        }
        if let plain = parts.first(where: { $0.lowercased().hasPrefix("filename=") }) {
            let name = plain.dropFirst("filename=".count).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            return name.isEmpty ? nil : name
        }
        return nil
    }
}
