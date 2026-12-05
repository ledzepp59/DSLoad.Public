import Foundation

/// Une tâche Download Station, quelle que soit la version de l'API qui l'a renvoyée.
public struct DownloadTask: Identifiable, Hashable, Sendable {
    public enum Status: String, Sendable, CaseIterable {
        case waiting, downloading, paused, finishing, finished, hashChecking, seeding,
             fileHostingWaiting, extracting, preprocessing, captchaNeeded, error, unknown

        /// `SYNO.DownloadStation.Task` (DSM 6) renvoie des chaînes.
        public init(legacy value: String) {
            switch value {
            case "waiting": self = .waiting
            case "downloading": self = .downloading
            case "paused": self = .paused
            case "finishing": self = .finishing
            case "finished": self = .finished
            case "hash_checking": self = .hashChecking
            case "seeding": self = .seeding
            case "filehosting_waiting": self = .fileHostingWaiting
            case "extracting": self = .extracting
            case "error": self = .error
            default: self = value.hasPrefix("error") ? .error : .unknown
            }
        }

        /// `SYNO.DownloadStation2.Task` (DSM 7) renvoie des entiers ; ≥ 100 : erreur.
        public init(code: Int) {
            switch code {
            case 1: self = .waiting
            case 2: self = .downloading
            case 3: self = .paused
            case 4: self = .finishing
            case 5: self = .finished
            case 6: self = .hashChecking
            case 7, 8: self = .seeding
            case 9: self = .fileHostingWaiting
            case 10: self = .extracting
            case 11, 12, 14: self = .preprocessing
            case 13: self = .finished
            case 15: self = .captchaNeeded
            case 100...: self = .error
            default: self = .unknown
            }
        }

        public var isActive: Bool {
            switch self {
            case .waiting, .downloading, .finishing, .hashChecking, .fileHostingWaiting, .extracting, .preprocessing: true
            default: false
            }
        }

        public var isComplete: Bool { self == .finished || self == .seeding }
        public var canPause: Bool { isActive }
        public var canResume: Bool { self == .paused || self == .error }

        public var localizedName: String {
            switch self {
            case .waiting: "En attente"
            case .downloading: "Téléchargement"
            case .paused: "En pause"
            case .finishing: "Finalisation"
            case .finished: "Terminé"
            case .hashChecking: "Vérification"
            case .seeding: "Partage"
            case .fileHostingWaiting: "Attente hébergeur"
            case .extracting: "Extraction"
            case .preprocessing: "Préparation"
            case .captchaNeeded: "Captcha requis"
            case .error: "Erreur"
            case .unknown: "Inconnu"
            }
        }
    }

    public var id: String
    public var title: String
    public var status: Status
    /// Détail brut de l'erreur côté NAS (ex. `broken_link`), si fourni.
    public var statusDetail: String?
    public var size: Int64
    public var downloaded: Int64
    public var downloadSpeed: Int64
    public var destination: String?
    public var uri: String?
    public var createdAt: Date?

    public init(
        id: String, title: String, status: Status, statusDetail: String? = nil,
        size: Int64 = 0, downloaded: Int64 = 0, downloadSpeed: Int64 = 0,
        destination: String? = nil, uri: String? = nil, createdAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.statusDetail = statusDetail
        self.size = size
        self.downloaded = downloaded
        self.downloadSpeed = downloadSpeed
        self.destination = destination
        self.uri = uri
        self.createdAt = createdAt
    }

    /// Progression entre 0 et 1 (`nil` si la taille est encore inconnue).
    public var progress: Double? {
        if status.isComplete { return 1 }
        guard size > 0 else { return nil }
        return min(1, max(0, Double(downloaded) / Double(size)))
    }

    /// Temps restant estimé, en secondes.
    public var estimatedTimeRemaining: TimeInterval? {
        guard status == .downloading, downloadSpeed > 0, size > downloaded else { return nil }
        return TimeInterval(size - downloaded) / TimeInterval(downloadSpeed)
    }
}
