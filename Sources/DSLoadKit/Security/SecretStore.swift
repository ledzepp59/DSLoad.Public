import Foundation

/// Emplacement d'un secret. Les secrets ne sont jamais écrits ailleurs que dans le Trousseau.
public struct SecretKey: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) { self.rawValue = rawValue }

    public static func password(nas: UUID) -> SecretKey { SecretKey("nas.\(nas.uuidString).password") }
    /// Jeton d'appareil (« did ») renvoyé par DSM : évite de redemander le code OTP.
    public static func deviceToken(nas: UUID) -> SecretKey { SecretKey("nas.\(nas.uuidString).did") }
    /// Graine TOTP facultative pour générer les codes automatiquement.
    public static func totpSecret(nas: UUID) -> SecretKey { SecretKey("nas.\(nas.uuidString).totp") }
    /// Numéro de série du NAS (pas un secret : il sert à vérifier qu'une adresse distante
    /// mène bien à ce NAS ; partagé par iCloud pour que l'iPhone le connaisse déjà).
    public static func serial(nas: UUID) -> SecretKey { SecretKey("nas.\(nas.uuidString).serial") }
    /// Session DSM en cours (adresse, identifiant de session, APIs) : évite découverte et
    /// connexion à chaque envoi depuis Safari, Partager ou les widgets. Propre à l'appareil.
    public static func session(nas: UUID) -> SecretKey { SecretKey("nas.\(nas.uuidString).session") }
    public static let oneFichierAPIKey = SecretKey("1fichier.apikey")
    /// Mots de passe d'archives à essayer lors de l'extraction (un par ligne).
    public static let archivePasswords = SecretKey("archives.passwords")

    /// Peut être partagé entre les appareils par le Trousseau iCloud. Le jeton d'appareil DSM,
    /// délivré à un appareil précis, reste local : un nouvel appareil demande le code OTP une fois.
    public var isSynchronizable: Bool { !rawValue.hasSuffix(".did") && !rawValue.hasSuffix(".session") }

    /// Libellé visible dans l'app Mots de passe / Trousseau d'accès.
    public var label: String {
        if rawValue.hasSuffix(".password") { return "mot de passe NAS" }
        if rawValue.hasSuffix(".did") { return "jeton d'appareil DSM" }
        if rawValue.hasSuffix(".totp") { return "clé OTP" }
        if rawValue.hasSuffix(".serial") { return "numéro de série du NAS" }
        if rawValue.hasSuffix(".session") { return "session DSM" }
        if rawValue == "1fichier.apikey" { return "clé API 1fichier" }
        if rawValue == "archives.passwords" { return "mots de passe d'archives" }
        return rawValue
    }

    /// Tous les secrets connus pour ces NAS (pour une migration vers / depuis iCloud).
    public static func all(for nasIDs: [UUID]) -> [SecretKey] {
        nasIDs.flatMap { [SecretKey.password(nas: $0), .totpSecret(nas: $0), .serial(nas: $0)] } + [.oneFichierAPIKey, .archivePasswords]
    }
}

public protocol SecretStore: Sendable {
    func string(for key: SecretKey) throws -> String?
    func set(_ value: String?, for key: SecretKey) throws
}

public extension SecretStore {
    func removeAll(nas: UUID) throws {
        for key in [SecretKey.password(nas: nas), .deviceToken(nas: nas), .totpSecret(nas: nas)] {
            try set(nil, for: key)
        }
    }
}

/// Stockage en mémoire, pour les tests et les aperçus SwiftUI.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private var values: [SecretKey: String]
    private let lock = NSLock()

    public init(_ values: [SecretKey: String] = [:]) { self.values = values }

    public func string(for key: SecretKey) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[key]
    }

    public func set(_ value: String?, for key: SecretKey) throws {
        lock.lock(); defer { lock.unlock() }
        values[key] = value
    }
}
