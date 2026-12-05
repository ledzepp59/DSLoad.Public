import Foundation

/// Parcours des dossiers du NAS (pour choisir la destination), via `SYNO.FileStation.List`.
public struct FileStationService: Sendable {
    public struct Folder: Hashable, Sendable, Identifiable, Decodable {
        public var name: String
        /// Chemin DSM, avec « / » initial (ex. `/video/Films`).
        public var path: String
        public var id: String { path }

        /// Chemin attendu par Download Station (sans « / » initial).
        public var destination: String { NASConfiguration.normalizeDestination(path) }

        public init(name: String, path: String) {
            self.name = name
            self.path = path
        }
    }

    public let client: SynologyClient

    public init(client: SynologyClient) { self.client = client }

    private func version() async throws -> Int {
        guard let descriptor = try await client.descriptor(for: SynologyAPI.fileStationList),
              let version = descriptor.version(preferred: 1...2) else {
            throw SynologyError.apiUnavailable(SynologyAPI.fileStationList)
        }
        return version
    }

    /// Dossiers partagés accessibles au compte.
    public func sharedFolders() async throws -> [Folder] {
        let data = try await client.call(
            api: SynologyAPI.fileStationList, version: try await version(), method: "list_share",
            parameters: [("sort_by", "name")]
        )
        struct Payload: Decodable { var shares: [Folder]? }
        return try JSONDecoder().decode(Payload.self, from: data).shares ?? []
    }

    /// Sous-dossiers d'un dossier.
    public func subfolders(of path: String) async throws -> [Folder] {
        let data = try await client.call(
            api: SynologyAPI.fileStationList, version: try await version(), method: "list",
            parameters: [("folder_path", path), ("filetype", "dir"), ("sort_by", "name")]
        )
        struct Payload: Decodable { var files: [Folder]? }
        return try JSONDecoder().decode(Payload.self, from: data).files ?? []
    }

    // MARK: Espace libre

    /// Espace d'un dossier partagé (et donc de son volume).
    public struct ShareSpace: Hashable, Sendable {
        public var name: String
        public var path: String
        public var free: Int64
        public var total: Int64
        public var readOnly: Bool

        public init(name: String, path: String, free: Int64, total: Int64, readOnly: Bool = false) {
            self.name = name
            self.path = path
            self.free = free
            self.total = total
            self.readOnly = readOnly
        }
    }

    public func shareSpaces() async throws -> [ShareSpace] {
        let data = try await client.call(
            api: SynologyAPI.fileStationList, version: try await version(), method: "list_share",
            parameters: [("additional", #"["volume_status"]"#)]
        )
        return try Self.decodeShareSpaces(data)
    }

    static func decodeShareSpaces(_ data: Data) throws -> [ShareSpace] {
        struct Payload: Decodable {
            struct Share: Decodable {
                struct Additional: Decodable {
                    struct Volume: Decodable { var freespace: FlexibleInt?; var totalspace: FlexibleInt?; var readonly: Bool? }
                    var volume_status: Volume?
                }
                var name: String
                var path: String
                var additional: Additional?
            }
            var shares: [Share]?
        }
        return try JSONDecoder().decode(Payload.self, from: data).shares?.compactMap { share in
            guard let volume = share.additional?.volume_status, let free = volume.freespace?.value else { return nil }
            return ShareSpace(name: share.name, path: share.path, free: free, total: volume.totalspace?.value ?? 0, readOnly: volume.readonly ?? false)
        } ?? []
    }

    // MARK: Recherche

    public struct FoundFile: Hashable, Sendable {
        public var name: String
        public var path: String
        public var size: Int64?
    }

    /// Recherche récursive de fichiers dont le nom contient `pattern`, dans ces dossiers.
    /// La recherche DSM est asynchrone : on interroge son avancement jusqu'à `timeout`.
    public func search(pattern: String, in folders: [String], timeout: TimeInterval = 6) async throws -> [FoundFile] {
        guard !folders.isEmpty, !pattern.isEmpty else { return [] }
        guard let descriptor = try await client.descriptor(for: SynologyAPI.fileStationSearch),
              let version = descriptor.version(preferred: 1...2) else {
            throw SynologyError.apiUnavailable(SynologyAPI.fileStationSearch)
        }
        let folderValue = version >= 2 ? DownloadStationService.json(folders) : folders.joined(separator: ",")
        let started = try await client.call(
            api: SynologyAPI.fileStationSearch, version: version, method: "start",
            parameters: [("folder_path", folderValue), ("pattern", pattern), ("recursive", "true"), ("filetype", "file")]
        )
        struct Start: Decodable { var taskid: String }
        let taskID = try JSONDecoder().decode(Start.self, from: started).taskid
        let taskValue = version >= 2 ? DownloadStationService.json(taskID) : taskID

        var found: [FoundFile] = []
        let deadline = Date().addingTimeInterval(timeout)
        defer {
            // Toujours arrêter la recherche sur le NAS (même si l'envoi a interrompu l'analyse) :
            // une recherche oubliée occupe les disques et ralentit les téléchargements.
            let client = self.client
            Task.detached {
                _ = try? await client.call(api: SynologyAPI.fileStationSearch, version: version, method: "stop", parameters: [("taskid", taskValue)])
                _ = try? await client.call(api: SynologyAPI.fileStationSearch, version: version, method: "clean", parameters: [("taskid", taskValue)])
            }
        }
        while true {
            try await Task.sleep(nanoseconds: 400_000_000)
            let data = try await client.call(
                api: SynologyAPI.fileStationSearch, version: version, method: "list",
                parameters: [("taskid", taskValue), ("offset", "0"), ("limit", "200"), ("additional", #"["size"]"#)]
            )
            let page = try Self.decodeSearch(data)
            found = page.files
            if page.finished || Date() > deadline { break }
        }
        return found
    }

    static func decodeSearch(_ data: Data) throws -> (files: [FoundFile], finished: Bool) {
        struct Payload: Decodable {
            struct File: Decodable {
                struct Additional: Decodable { var size: FlexibleInt? }
                var name: String
                var path: String
                var isdir: Bool?
                var additional: Additional?
            }
            var finished: Bool?
            var files: [File]?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        let files = (payload.files ?? []).filter { $0.isdir != true }.map {
            FoundFile(name: $0.name, path: $0.path, size: $0.additional?.size?.value)
        }
        return (files, payload.finished ?? true)
    }
}

public extension NASConnection {
    func shareSpaces(interactive: Bool = false) async throws -> [FileStationService.ShareSpace] {
        let client = try await connect(interactive: interactive)
        return try await FileStationService(client: client).shareSpaces()
    }

    func search(pattern: String, in folders: [String], interactive: Bool = false) async throws -> [FileStationService.FoundFile] {
        let client = try await connect(interactive: interactive)
        return try await FileStationService(client: client).search(pattern: pattern, in: folders)
    }

    func sharedFolders() async throws -> [FileStationService.Folder] {
        let client = try await connect()
        return try await FileStationService(client: client).sharedFolders()
    }

    func subfolders(of path: String) async throws -> [FileStationService.Folder] {
        let client = try await connect()
        return try await FileStationService(client: client).subfolders(of: path)
    }
}
