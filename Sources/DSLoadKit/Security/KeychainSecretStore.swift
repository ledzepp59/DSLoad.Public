#if canImport(Security)
import Foundation
import Security

public enum KeychainError: Error, Sendable, Equatable {
    case unexpectedStatus(OSStatus)
}

/// Secrets dans le Trousseau (éléments « mot de passe générique »).
///
/// - Avec `synchronizes`, les secrets partageables (mots de passe, clés) vont dans le
///   **Trousseau iCloud**, chiffré de bout en bout : tous les appareils Apple du compte les
///   reçoivent. Le jeton d'appareil DSM reste toujours propre à l'appareil (voir
///   `SecretKey.isSynchronizable`).
/// - Avec un groupe d'accès partagé, l'app et ses extensions (Safari, Partager, widgets)
///   lisent les mêmes secrets, ce qui permet d'envoyer un lien sans ouvrir l'app.
/// - Une app non signée (compilée sans compte développeur) n'a pas accès à ce Trousseau :
///   on se replie alors sur le Trousseau classique de macOS, local et sans partage.
public struct KeychainSecretStore: SecretStore {
    public let service: String
    public let accessGroup: String?
    public let synchronizes: Bool

    public init(service: String = "DSLoad", accessGroup: String? = nil, synchronizes: Bool = false) {
        self.service = service
        self.accessGroup = accessGroup.flatMap { $0.isEmpty || $0.hasPrefix(".") || $0.hasPrefix("$(") ? nil : $0 }
        self.synchronizes = synchronizes
    }

    /// Requête qui trouve l'élément qu'il soit local ou synchronisé.
    /// `legacy` : Trousseau classique, pour une app sans signature d'équipe.
    private func baseQuery(_ key: SecretKey, legacy: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        if !legacy {
            query[kSecUseDataProtectionKeychain as String] = true
            query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
            if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        }
        return query
    }

    /// Exécute l'opération sur le Trousseau moderne, puis sur le classique si l'app n'a pas
    /// les autorisations nécessaires (non signée).
    private func withFallback(_ operation: (_ legacy: Bool) -> OSStatus) -> OSStatus {
        if Self.legacyOnly.value { return operation(true) }
        let status = operation(false)
        guard status == errSecMissingEntitlement else { return status }
        Self.legacyOnly.value = true
        return operation(true)
    }

    private static let legacyOnly = LockedFlag()

    public func string(for key: SecretKey) throws -> String? {
        var result: AnyObject?
        let status = withFallback { legacy in
            var query = baseQuery(key, legacy: legacy)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            result = nil
            return SecItemCopyMatching(query as CFDictionary, &result)
        }
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func set(_ value: String?, for key: SecretKey) throws {
        // On supprime toute version existante (locale ou iCloud) avant d'écrire : un secret
        // ne doit exister qu'en un exemplaire, avec le bon mode de synchronisation.
        let deleteStatus = withFallback { legacy in SecItemDelete(baseQuery(key, legacy: legacy) as CFDictionary) }
        guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(deleteStatus)
        }
        guard let value else { return }

        let status = withFallback { legacy in
            let synced = !legacy && synchronizes && key.isSynchronizable
            var add = baseQuery(key, legacy: legacy)
            if !legacy {
                add[kSecAttrSynchronizable as String] = synced ? kCFBooleanTrue : kCFBooleanFalse
                add[kSecAttrAccessible as String] = synced ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            }
            add[kSecValueData as String] = Data(value.utf8)
            add[kSecAttrLabel as String] = "DSLoad — \(key.label)"
            return SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError.unexpectedStatus(status) }
    }

    /// Passage de la version non signée à la version signée : les secrets enregistrés dans le
    /// Trousseau classique sont recopiés dans le Trousseau partagé (et iCloud), puis effacés de
    /// l'ancien. Renvoie le nombre de secrets repris. macOS peut demander une fois l'accès à
    /// chacun (« Toujours autoriser »).
    @discardableResult
    public func importLegacy(_ keys: [SecretKey]) -> Int {
        guard !Self.legacyOnly.value else { return 0 }
        var imported = 0
        for key in keys {
            var modern = baseQuery(key, legacy: false)
            modern[kSecMatchLimit as String] = kSecMatchLimitOne
            guard SecItemCopyMatching(modern as CFDictionary, nil) == errSecItemNotFound else { continue }
            var legacy = baseQuery(key, legacy: true)
            legacy[kSecReturnData as String] = true
            legacy[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            guard SecItemCopyMatching(legacy as CFDictionary, &result) == errSecSuccess,
                  let data = result as? Data, let value = String(data: data, encoding: .utf8) else { continue }
            do {
                try set(value, for: key)
                SecItemDelete(baseQuery(key, legacy: true) as CFDictionary)
                imported += 1
            } catch {
                continue
            }
        }
        return imported
    }

    /// Réécrit ces secrets selon le mode de synchronisation actuel (activation / désactivation d'iCloud).
    public func migrate(_ keys: [SecretKey]) {
        for key in keys {
            if let value = try? string(for: key) { try? set(value, for: key) }
        }
    }
}

/// Indicateur partagé entre threads (le Trousseau est appelé depuis l'app et ses tâches de fond).
private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}
#endif
