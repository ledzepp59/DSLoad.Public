import Foundation

/// Liens déposés par l'extension Safari ou l'extension Partager, en attente d'être envoyés.
public struct InboxItem: Codable, Identifiable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case safari, share, urlScheme, app }

    public var id: UUID
    public var urls: [URL]
    public var source: Source
    public var pageTitle: String?
    public var createdAt: Date

    public init(id: UUID = UUID(), urls: [URL], source: Source, pageTitle: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.urls = urls
        self.source = source
        self.pageTitle = pageTitle
        self.createdAt = createdAt
    }
}

/// File d'attente sur disque dans le conteneur App Group partagé entre l'app et ses extensions.
/// Un fichier JSON par dépôt, écrit de façon atomique : pas besoin de verrou entre processus.
public struct SharedInbox: Sendable {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    /// Conteneur App Group (`group.<identifiant de l'app>`) ; `nil` si l'entitlement est absent.
    public static func appGroup(_ identifier: String) -> SharedInbox? {
        #if os(macOS)
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else { return nil }
        return SharedInbox(directory: container.appendingPathComponent("Inbox", isDirectory: true))
        #else
        return nil
        #endif
    }

    @discardableResult
    public func post(_ item: InboxItem) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = directory.appendingPathComponent("\(item.id.uuidString).json")
        try encoder.encode(item).write(to: file, options: .atomic)
        return file
    }

    /// Lit et retire tous les éléments en attente, du plus ancien au plus récent.
    public func drain() -> [InboxItem] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var items: [InboxItem] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let item = try? decoder.decode(InboxItem.self, from: data) {
                items.append(item)
            }
            try? FileManager.default.removeItem(at: file)
        }
        return items.sorted { $0.createdAt < $1.createdAt }
    }
}
