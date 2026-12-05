import Foundation

/// Réglages de l'app (sans aucun secret), enregistrés en JSON dans le conteneur partagé.
public struct AppSettings: Codable, Equatable, Sendable {
    public var nasList: [NASConfiguration]
    public var defaultNASID: UUID?
    public var rules: [RoutingRule]
    public var rulesEnabled: Bool
    /// Extraire automatiquement sur le NAS les archives (ZIP, RAR, 7z…) une fois téléchargées.
    public var autoExtract: Bool
    public var extractToSubfolder: Bool
    public var notifyOnCompletion: Bool
    /// Proposer d'envoyer les liens copiés dans le presse-papiers.
    public var watchClipboard: Bool
    /// Envoyer sans confirmation les liens reçus de Safari / du menu Partager.
    public var sendImmediately: Bool
    public var refreshInterval: TimeInterval
    /// Synchroniser réglages (iCloud) et identifiants (Trousseau iCloud) entre les appareils.
    public var iCloudSync: Bool
    /// Avec une clé API 1fichier : envoyer au NAS des liens premium directs.
    public var oneFichierDirectLinks: Bool
    /// Notification quand un lien de téléchargement est copié alors que DSLoad est en arrière-plan.
    public var notifyCopiedLinks: Bool
    /// Mode nuit : pause automatique à certaines heures et pendant les appels.
    public var quietHours: QuietHours

    public init(
        nasList: [NASConfiguration] = [],
        defaultNASID: UUID? = nil,
        rules: [RoutingRule] = Router.suggestedRules(),
        rulesEnabled: Bool = false,
        autoExtract: Bool = false,
        extractToSubfolder: Bool = true,
        notifyOnCompletion: Bool = true,
        watchClipboard: Bool = true,
        sendImmediately: Bool = false,
        refreshInterval: TimeInterval = 2,
        iCloudSync: Bool = true,
        oneFichierDirectLinks: Bool = true,
        notifyCopiedLinks: Bool = true,
        quietHours: QuietHours = QuietHours()
    ) {
        self.nasList = nasList
        self.defaultNASID = defaultNASID
        self.rules = rules
        self.rulesEnabled = rulesEnabled
        self.autoExtract = autoExtract
        self.extractToSubfolder = extractToSubfolder
        self.notifyOnCompletion = notifyOnCompletion
        self.watchClipboard = watchClipboard
        self.sendImmediately = sendImmediately
        self.refreshInterval = refreshInterval
        self.iCloudSync = iCloudSync
        self.oneFichierDirectLinks = oneFichierDirectLinks
        self.notifyCopiedLinks = notifyCopiedLinks
        self.quietHours = quietHours
    }

    /// Décodage tolérant : une clé absente (ancienne version) prend sa valeur par défaut.
    public init(from decoder: Decoder) throws {
        let defaults = AppSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nasList = try c.decodeIfPresent([NASConfiguration].self, forKey: .nasList) ?? defaults.nasList
        defaultNASID = try c.decodeIfPresent(UUID.self, forKey: .defaultNASID)
        rules = try c.decodeIfPresent([RoutingRule].self, forKey: .rules) ?? defaults.rules
        rulesEnabled = try c.decodeIfPresent(Bool.self, forKey: .rulesEnabled) ?? defaults.rulesEnabled
        autoExtract = try c.decodeIfPresent(Bool.self, forKey: .autoExtract) ?? defaults.autoExtract
        extractToSubfolder = try c.decodeIfPresent(Bool.self, forKey: .extractToSubfolder) ?? defaults.extractToSubfolder
        notifyOnCompletion = try c.decodeIfPresent(Bool.self, forKey: .notifyOnCompletion) ?? defaults.notifyOnCompletion
        watchClipboard = try c.decodeIfPresent(Bool.self, forKey: .watchClipboard) ?? defaults.watchClipboard
        sendImmediately = try c.decodeIfPresent(Bool.self, forKey: .sendImmediately) ?? defaults.sendImmediately
        refreshInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .refreshInterval) ?? defaults.refreshInterval
        iCloudSync = try c.decodeIfPresent(Bool.self, forKey: .iCloudSync) ?? defaults.iCloudSync
        oneFichierDirectLinks = try c.decodeIfPresent(Bool.self, forKey: .oneFichierDirectLinks) ?? defaults.oneFichierDirectLinks
        notifyCopiedLinks = try c.decodeIfPresent(Bool.self, forKey: .notifyCopiedLinks) ?? defaults.notifyCopiedLinks
        quietHours = (try? c.decodeIfPresent(QuietHours.self, forKey: .quietHours)) ?? defaults.quietHours
    }

    public var defaultNAS: NASConfiguration? {
        nasList.first { $0.id == defaultNASID } ?? nasList.first
    }

    /// Retrouve un NAS par UUID ou par nom (insensible à la casse), pour `dsload://add?nas=Bureau`.
    public func nas(matching reference: String?) -> NASConfiguration? {
        guard let reference, !reference.isEmpty else { return nil }
        if let id = UUID(uuidString: reference), let match = nasList.first(where: { $0.id == id }) { return match }
        return nasList.first { $0.name.compare(reference, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    // MARK: Fichier

    public static func load(from url: URL) -> AppSettings {
        guard let data = try? Data(contentsOf: url), let settings = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return settings
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
