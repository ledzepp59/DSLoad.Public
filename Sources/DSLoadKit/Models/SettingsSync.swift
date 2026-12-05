import Foundation

/// Réglages tels que stockés dans iCloud (stockage clé-valeur), avec leur date de modification.
public struct CloudSettingsEnvelope: Codable, Equatable, Sendable {
    public var settings: AppSettings
    public var modifiedAt: Date
    /// Appareil à l'origine de la modification (affiché dans les réglages).
    public var device: String

    public init(settings: AppSettings, modifiedAt: Date, device: String) {
        self.settings = settings
        self.modifiedAt = modifiedAt
        self.device = device
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) -> CloudSettingsEnvelope? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CloudSettingsEnvelope.self, from: data)
    }
}

/// Que faire à l'arrivée de réglages iCloud (ou au lancement) ? La modification la plus
/// récente l'emporte ; un appareil neuf (aucun NAS) adopte toujours les réglages iCloud.
public enum SettingsSyncDecision: Equatable, Sendable {
    case applyRemote
    case pushLocal
    case nothing

    public static func decide(local: AppSettings, localModifiedAt: Date?, remote: CloudSettingsEnvelope?) -> SettingsSyncDecision {
        guard let remote else { return local.nasList.isEmpty ? .nothing : .pushLocal }
        if remote.settings == local { return .nothing }
        if local.nasList.isEmpty, !remote.settings.nasList.isEmpty { return .applyRemote }
        // Des réglages iCloud vides (appareil neuf, réinstallation) n'effacent jamais des NAS.
        if remote.settings.nasList.isEmpty, !local.nasList.isEmpty { return .pushLocal }
        guard let localModifiedAt else { return .applyRemote }
        if remote.modifiedAt > localModifiedAt { return .applyRemote }
        if remote.modifiedAt < localModifiedAt { return .pushLocal }
        return .nothing
    }
}
