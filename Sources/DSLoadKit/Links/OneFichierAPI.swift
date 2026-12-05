import Foundation

/// Accès facultatif à l'API 1fichier (clé API d'un compte premium, stockée dans le Trousseau).
/// Sert à afficher nom et taille des fichiers avant l'envoi, et à repérer les liens morts.
public struct OneFichierAPI: Sendable {
    public struct FileInfo: Decodable, Equatable, Sendable {
        public var url: String?
        public var filename: String
        public var size: Int64?
        public var checksum: String?

        enum CodingKeys: String, CodingKey { case url, filename, size, checksum }

        public init(url: String? = nil, filename: String, size: Int64? = nil, checksum: String? = nil) {
            self.url = url
            self.filename = filename
            self.size = size
            self.checksum = checksum
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            url = try container.decodeIfPresent(String.self, forKey: .url)
            filename = try container.decode(String.self, forKey: .filename)
            size = try container.decodeIfPresent(FlexibleInt.self, forKey: .size)?.value
            checksum = try container.decodeIfPresent(String.self, forKey: .checksum)
        }
    }

    public enum InfoError: Error, Equatable, Sendable {
        case notFound
        case unauthorized
        case rateLimited
        case unexpected(Int)
    }

    public let apiKey: String
    public let transport: any HTTPTransport

    public init(apiKey: String, transport: any HTTPTransport) {
        self.apiKey = apiKey
        self.transport = transport
    }

    public func info(for link: URL) async throws -> FileInfo {
        let body = try JSONSerialization.data(withJSONObject: ["url": link.absoluteString])
        let request = HTTPRequest(
            method: .post,
            url: URL(string: "https://api.1fichier.com/v1/file/info.cgi")!,
            headers: ["Authorization": "Bearer \(apiKey)", "Content-Type": "application/json"],
            body: body,
            timeout: 15
        )
        let response = try await transport.send(request)
        switch response.statusCode {
        case 200: break
        case 401, 403: throw InfoError.unauthorized
        case 404: throw InfoError.notFound
        case 429: throw InfoError.rateLimited
        default:
            // 1fichier renvoie parfois 200 avec {"status":"KO","message":"Resource not found #…"}.
            throw InfoError.unexpected(response.statusCode)
        }
        if let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
           (object["status"] as? String)?.uppercased() == "KO" {
            let message = (object["message"] as? String ?? "").lowercased()
            throw message.contains("not found") ? InfoError.notFound : InfoError.unexpected(200)
        }
        return try JSONDecoder().decode(FileInfo.self, from: response.body)
    }

    // MARK: Liens premium directs

    /// Demande à 1fichier un lien de téléchargement premium direct (`download/get_token.cgi`).
    /// Download Station le télécharge alors à pleine vitesse, sans module 1fichier ni compte
    /// configuré dans DSM. Le lien n'est pas restreint à l'adresse IP du Mac, pour que le NAS
    /// puisse l'utiliser même quand le Mac est ailleurs.
    public func directLink(for link: URL) async throws -> URL {
        let body = try JSONSerialization.data(withJSONObject: [
            "url": link.absoluteString, "inline": 0, "cdn": 0, "restrict_ip": 0, "no_ssl": 0,
        ] as [String: Any])
        let request = HTTPRequest(
            method: .post,
            url: URL(string: "https://api.1fichier.com/v1/download/get_token.cgi")!,
            headers: ["Authorization": "Bearer \(apiKey)", "Content-Type": "application/json"],
            body: body,
            timeout: 15
        )
        let response = try await transport.send(request)
        switch response.statusCode {
        case 200: break
        case 401, 403: throw InfoError.unauthorized
        case 404: throw InfoError.notFound
        case 429: throw InfoError.rateLimited
        default: throw InfoError.unexpected(response.statusCode)
        }
        guard let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            throw InfoError.unexpected(response.statusCode)
        }
        if (object["status"] as? String)?.uppercased() == "KO" {
            let message = (object["message"] as? String ?? "").lowercased()
            if message.contains("not found") { throw InfoError.notFound }
            if message.contains("flood") || message.contains("too many") { throw InfoError.rateLimited }
            if message.contains("premium") || message.contains("auth") || message.contains("key") { throw InfoError.unauthorized }
            throw InfoError.unexpected(200)
        }
        guard let string = object["url"] as? String, let direct = URL(string: string) else {
            throw InfoError.unexpected(response.statusCode)
        }
        return direct
    }

    /// Remplace les liens 1fichier par des liens premium directs (les autres liens sont inchangés).
    /// En cas d'échec, le lien d'origine est conservé et la raison est renvoyée.
    public func resolveDirectLinks(_ links: [URL], pause: TimeInterval = 1) async -> (links: [URL], problems: [String]) {
        var resolved: [URL] = []
        var problems: [String] = []
        var first = true
        for link in links {
            guard LinkExtractor.isOneFichier(link) else {
                resolved.append(link)
                continue
            }
            // 1fichier limite la fréquence des appels à son API.
            if !first, pause > 0 { try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
            first = false
            do {
                resolved.append(try await directLink(for: link))
            } catch InfoError.rateLimited {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if let direct = try? await directLink(for: link) {
                    resolved.append(direct)
                } else {
                    resolved.append(link)
                    problems.append("\(link.absoluteString) : API 1fichier saturée, lien envoyé tel quel")
                }
            } catch {
                resolved.append(link)
                problems.append("\(link.absoluteString) : \(Self.describe(error)), lien envoyé tel quel")
            }
        }
        return (resolved, problems)
    }

    public static func describe(_ error: Error) -> String {
        switch error as? InfoError {
        case .notFound?: "fichier introuvable ou supprimé"
        case .unauthorized?: "clé API refusée (compte premium requis)"
        case .rateLimited?: "trop de demandes à l'API 1fichier"
        case let .unexpected(code)?: "réponse inattendue de 1fichier (\(code))"
        case nil: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
