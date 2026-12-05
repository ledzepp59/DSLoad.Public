import Foundation

/// Résumé léger des téléchargements, écrit par l'app dans le conteneur partagé
/// et lu par les widgets (qui n'ont pas accès aux identifiants des NAS).
public struct DownloadsSnapshot: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var nasName: String
        public var status: String
        public var progress: Double?
        public var speed: Int64
        public var remaining: TimeInterval?
        public var isActive: Bool
        public var isComplete: Bool
        public var size: Int64
        public var downloaded: Int64
        public var isError: Bool

        public init(task: DownloadTask, nasName: String) {
            id = "\(nasName)/\(task.id)"
            title = task.title
            self.nasName = nasName
            status = task.status.localizedName
            progress = task.progress
            speed = task.downloadSpeed
            remaining = task.estimatedTimeRemaining
            isActive = task.status.isActive
            isComplete = task.status.isComplete
            size = task.size
            downloaded = task.downloaded
            isError = task.status == .error
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            title = try c.decode(String.self, forKey: .title)
            nasName = try c.decode(String.self, forKey: .nasName)
            status = try c.decode(String.self, forKey: .status)
            progress = try c.decodeIfPresent(Double.self, forKey: .progress)
            speed = try c.decodeIfPresent(Int64.self, forKey: .speed) ?? 0
            remaining = try c.decodeIfPresent(TimeInterval.self, forKey: .remaining)
            isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
            isComplete = try c.decodeIfPresent(Bool.self, forKey: .isComplete) ?? false
            size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
            downloaded = try c.decodeIfPresent(Int64.self, forKey: .downloaded) ?? 0
            isError = try c.decodeIfPresent(Bool.self, forKey: .isError) ?? false
        }

        /// Estimation de l'état à une date future, en supposant un débit constant.
        public func projected(after interval: TimeInterval) -> Item {
            guard isActive, speed > 0, size > 0, interval > 0 else { return self }
            var copy = self
            copy.downloaded = min(size, downloaded + Int64(Double(speed) * interval))
            copy.progress = Double(copy.downloaded) / Double(size)
            copy.remaining = copy.downloaded >= size ? nil : TimeInterval(size - copy.downloaded) / TimeInterval(speed)
            if copy.downloaded >= size {
                copy.isActive = false
                copy.isComplete = true
                copy.speed = 0
                copy.status = "Terminé"
            }
            return copy
        }

        /// Date de fin estimée.
        public func estimatedEnd(from date: Date) -> Date? {
            remaining.map { date.addingTimeInterval($0) }
        }
    }

    /// Instantané projeté `interval` secondes plus tard (pour les entrées de widget intermédiaires).
    public func projected(to date: Date) -> DownloadsSnapshot {
        let interval = date.timeIntervalSince(updatedAt)
        return DownloadsSnapshot(updatedAt: updatedAt, items: items.map { $0.projected(after: interval) }, nasStatus: nasStatus)
    }

    /// État de chaque NAS (pour les widgets) : nom → modèle / problème éventuel.
    public struct NASStatus: Codable, Equatable, Sendable {
        public var name: String
        public var model: String?
        public var isReachable: Bool
        public var message: String?
        /// L'app attend une action de l'utilisateur (code OTP, mot de passe) : les extensions
        /// ne doivent pas tenter de connexion (DSM bloque l'adresse après trop d'échecs).
        public var needsLogin: Bool

        public init(name: String, model: String? = nil, isReachable: Bool, message: String? = nil, needsLogin: Bool = false) {
            self.name = name
            self.model = model
            self.isReachable = isReachable
            self.message = message
            self.needsLogin = needsLogin
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            isReachable = try c.decodeIfPresent(Bool.self, forKey: .isReachable) ?? false
            message = try c.decodeIfPresent(String.self, forKey: .message)
            needsLogin = try c.decodeIfPresent(Bool.self, forKey: .needsLogin) ?? false
        }
    }

    public var updatedAt: Date
    public var items: [Item]
    public var nasStatus: [NASStatus]

    public init(updatedAt: Date = Date(), items: [Item], nasStatus: [NASStatus] = []) {
        self.updatedAt = updatedAt
        self.items = items
        self.nasStatus = nasStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        items = try c.decode([Item].self, forKey: .items)
        nasStatus = try c.decodeIfPresent([NASStatus].self, forKey: .nasStatus) ?? []
    }

    public static let empty = DownloadsSnapshot(updatedAt: .distantPast, items: [])

    public var active: [Item] { items.filter(\.isActive) }
    public var totalSpeed: Int64 { active.reduce(0) { $0 + $1.speed } }
    public var recentlyCompleted: [Item] { items.filter(\.isComplete) }

    /// Progression globale des tâches actives dont la taille est connue.
    public var overallProgress: Double? {
        let values = active.compactMap(\.progress)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Construit l'instantané : tâches actives d'abord (les plus avancées en tête), puis les terminées.
    public static func make(
        from tasksByNAS: [(nasName: String, tasks: [DownloadTask])],
        nasStatus: [NASStatus] = [],
        date: Date = Date(),
        limit: Int = 12
    ) -> DownloadsSnapshot {
        let all = tasksByNAS.flatMap { entry in entry.tasks.map { Item(task: $0, nasName: entry.nasName) } }
        let active = all.filter(\.isActive).sorted { ($0.progress ?? 0) > ($1.progress ?? 0) }
        let others = all.filter { !$0.isActive }
        return DownloadsSnapshot(updatedAt: date, items: Array((active + others).prefix(limit)), nasStatus: nasStatus)
    }

    /// Fin estimée du dernier téléchargement actif. Pour un instantané projeté, passer la date
    /// de projection (le temps restant y est déjà recalculé).
    public func estimatedCompletion(at date: Date? = nil) -> Date? {
        active.compactMap { $0.estimatedEnd(from: date ?? updatedAt) }.max()
    }

    // MARK: Stockage partagé

    public static func url(in container: URL) -> URL { container.appendingPathComponent("snapshot.json") }

    public func write(to container: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try encoder.encode(self).write(to: Self.url(in: container), options: .atomic)
    }

    public static func read(from container: URL) -> DownloadsSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url(in: container)),
              let snapshot = try? decoder.decode(DownloadsSnapshot.self, from: data) else { return .empty }
        return snapshot
    }
}
