import Foundation

/// Registre des données téléchargées par les NAS, jour par jour, par NAS et par source.
///
/// Download Station ne garde pas d'historique : DSLoad note à chaque relevé combien chaque
/// tâche a progressé depuis le relevé précédent. Une tâche vue pour la première fois compte
/// pour ce qu'elle a déjà téléchargé, au jour de sa création.
public struct UsageLedger: Codable, Equatable, Sendable {
    /// Jour (« 2026-10-29 ») → « NAS|source » → octets.
    public private(set) var days: [String: [String: Int64]] = [:]
    /// Dernière quantité vue par tâche (« NAS|id »).
    var lastSeen: [String: Int64] = [:]
    public private(set) var since: Date?

    public init() {}

    public struct Entry: Hashable, Sendable {
        public var day: Date
        public var nas: String
        public var source: String
        public var bytes: Int64
    }

    // MARK: Relevés

    /// Ajoute la progression des tâches d'un NAS. Renvoie `true` si le registre a changé.
    @discardableResult
    public mutating func record(tasks: [DownloadTask], nas: String, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        if since == nil { since = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down)) }
        var changed = false
        var present: Set<String> = []
        for task in tasks {
            let key = "\(nas)|\(task.id)"
            present.insert(key)
            let current = max(0, task.status.isComplete ? max(task.downloaded, task.size) : task.downloaded)
            let previous = lastSeen[key]
            let delta: Int64
            let day: Date
            if let previous {
                // Tâche relancée depuis zéro : on repart de la nouvelle valeur.
                delta = current >= previous ? current - previous : current
                day = now
            } else {
                delta = current
                day = min(task.createdAt ?? now, now)
            }
            if previous != current {
                lastSeen[key] = current
                changed = true
            }
            guard delta > 0 else { continue }
            let bucket = "\(nas)|\(Self.source(for: task))"
            days[Self.dayKey(day, calendar: calendar), default: [:]][bucket, default: 0] += delta
        }
        // Tâches supprimées du NAS : on les oublie (leurs octets restent comptés).
        for key in lastSeen.keys where key.hasPrefix("\(nas)|") && !present.contains(key) {
            lastSeen[key] = nil
            changed = true
        }
        return changed
    }

    /// Source d'une tâche : 1fichier, Torrent, ou nom de l'hébergeur.
    public static func source(for task: DownloadTask) -> String {
        guard let uri = task.uri, !uri.isEmpty else { return task.status == .seeding ? "Torrent" : "Autre" }
        let lower = uri.lowercased()
        if lower.hasPrefix("magnet:") || lower.hasSuffix(".torrent") || task.status == .seeding { return "Torrent" }
        if lower.hasPrefix("ed2k:") { return "eMule" }
        guard let url = URL(string: uri), let host = url.host?.lowercased() else { return "Autre" }
        if LinkExtractor.isOneFichier(url) { return "1fichier" }
        let parts = host.split(separator: ".")
        return parts.count >= 2 ? parts.suffix(2).joined(separator: ".") : host
    }

    // MARK: Lecture

    public func entries(calendar: Calendar = .current) -> [Entry] {
        days.flatMap { day, buckets -> [Entry] in
            guard let date = Self.date(fromKey: day, calendar: calendar) else { return [] }
            return buckets.map { bucket, bytes in
                let parts = bucket.split(separator: "|", maxSplits: 1).map(String.init)
                return Entry(day: date, nas: parts.first ?? "?", source: parts.count > 1 ? parts[1] : "Autre", bytes: bytes)
            }
        }
        .sorted { $0.day < $1.day }
    }

    /// Total depuis `start` (inclus, au jour près).
    public func total(since start: Date, calendar: Calendar = .current) -> Int64 {
        let from = calendar.startOfDay(for: start)
        return entries(calendar: calendar).filter { $0.day >= from }.reduce(0) { $0 + $1.bytes }
    }

    /// Même suivi des tâches, historique effacé (remise à zéro).
    public func withoutHistory(now: Date = Date()) -> UsageLedger {
        var copy = self
        copy.days = [:]
        copy.since = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        return copy
    }

    public var total: Int64 { days.values.reduce(0) { $0 + $1.values.reduce(0, +) } }

    // MARK: Fichier

    public static let fileName = "usage.json"

    public static func read(from container: URL) -> UsageLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: container.appendingPathComponent(fileName)),
              let ledger = try? decoder.decode(UsageLedger.self, from: data) else { return UsageLedger() }
        return ledger
    }

    public func write(to container: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        try encoder.encode(self).write(to: container.appendingPathComponent(Self.fileName), options: .atomic)
    }

    // MARK: Jours

    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(fromKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
