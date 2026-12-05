import Foundation

/// Règle de rangement automatique : « les .mkv de 1fichier vont dans video/Films sur Bureau ».
/// Les règles sont évaluées dans l'ordre ; la première qui correspond l'emporte.
public struct RoutingRule: Codable, Hashable, Sendable, Identifiable {
    public enum Condition: Codable, Hashable, Sendable {
        /// Le domaine du lien contient ce texte (ex. `1fichier`).
        case host(String)
        /// Le nom de fichier se termine par l'une de ces extensions (sans point).
        case fileExtension([String])
        /// Le nom de fichier ou le lien contient ce mot-clé (insensible à la casse et aux accents).
        case keyword(String)
        /// Expression régulière appliquée au nom de fichier (ou au dernier élément du lien).
        case pattern(String)
        /// Épisode de série (`S01E02`, `1x02`…).
        case tvEpisode
    }

    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var conditions: [Condition]
    /// `nil` : NAS par défaut.
    public var nasID: UUID?
    /// Dossier de destination ; vide : dossier par défaut du NAS.
    public var destination: String

    public init(id: UUID = UUID(), name: String, isEnabled: Bool = true, conditions: [Condition], nasID: UUID? = nil, destination: String) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.conditions = conditions
        self.nasID = nasID
        self.destination = destination
    }

    /// Toutes les conditions doivent être remplies.
    public func matches(url: URL, fileName: String?) -> Bool {
        guard isEnabled, !conditions.isEmpty else { return false }
        return conditions.allSatisfy { $0.matches(url: url, fileName: fileName) }
    }
}

extension RoutingRule.Condition {
    func matches(url: URL, fileName: String?) -> Bool {
        let name = fileName ?? url.lastPathComponent
        switch self {
        case let .host(text):
            let needle = text.trimmingCharacters(in: .whitespaces).lowercased()
            return !needle.isEmpty && (url.host?.lowercased().contains(needle) ?? false)
        case let .fileExtension(extensions):
            let ext = (name as NSString).pathExtension.lowercased()
            return !ext.isEmpty && extensions.contains { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". ")) == ext }
        case let .keyword(word):
            let needle = Self.fold(word)
            return !needle.isEmpty && (Self.fold(name).contains(needle) || Self.fold(url.absoluteString).contains(needle))
        case let .pattern(pattern):
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
            let subject = name
            return regex.firstMatch(in: subject, range: NSRange(subject.startIndex..., in: subject)) != nil
        case .tvEpisode:
            return Self.tvEpisodeRegex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
    }

    private static let tvEpisodeRegex = try! NSRegularExpression(pattern: #"(?<![a-z0-9])(s\d{1,2}[ ._-]?e\d{1,3}|\d{1,2}x\d{2,3})(?![0-9])"#, options: [.caseInsensitive])

    static func fold(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    public var summary: String {
        switch self {
        case let .host(text): "Site contenant « \(text) »"
        case let .fileExtension(list): "Extension " + list.map { "." + $0 }.joined(separator: ", ")
        case let .keyword(word): "Contient « \(word) »"
        case let .pattern(pattern): "Correspond à /\(pattern)/"
        case .tvEpisode: "Épisode de série (S01E02…)"
        }
    }
}

/// Destination calculée pour un lien.
public struct RoutingDecision: Equatable, Sendable {
    public var nasID: UUID?
    public var destination: String?
    public var rule: RoutingRule?

    public init(nasID: UUID?, destination: String?, rule: RoutingRule?) {
        self.nasID = nasID
        self.destination = destination
        self.rule = rule
    }
}

public enum Router {
    public static func route(url: URL, fileName: String? = nil, rules: [RoutingRule]) -> RoutingDecision {
        guard let rule = rules.first(where: { $0.matches(url: url, fileName: fileName) }) else {
            return RoutingDecision(nasID: nil, destination: nil, rule: nil)
        }
        let destination = NASConfiguration.normalizeDestination(rule.destination)
        return RoutingDecision(nasID: rule.nasID, destination: destination.isEmpty ? nil : destination, rule: rule)
    }

    /// Règles proposées à la première ouverture (désactivables).
    public static func suggestedRules() -> [RoutingRule] {
        [
            RoutingRule(name: "Séries", conditions: [.tvEpisode], destination: "video/Séries"),
            RoutingRule(name: "Films", conditions: [.fileExtension(["mkv", "mp4", "avi", "m4v"])], destination: "video/Films"),
            RoutingRule(name: "Musique", conditions: [.fileExtension(["flac", "mp3", "m4a", "aac", "wav"])], destination: "music"),
            RoutingRule(name: "Logiciels & images disque", isEnabled: false, conditions: [.fileExtension(["dmg", "iso", "pkg", "zip"])], destination: "Logiciels"),
        ]
    }
}
