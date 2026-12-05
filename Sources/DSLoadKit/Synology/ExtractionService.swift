import Foundation

/// Extraction d'archives directement sur le NAS (`SYNO.FileStation.Extract`) :
/// ZIP, RAR (y compris multi-parties), 7z, tar… sans rien rapatrier sur le Mac / l'iPhone.
public struct ExtractionService: Sendable {
    public struct Status: Equatable, Sendable {
        public var finished: Bool
        public var progress: Double
        public var destination: String?
    }

    public let client: SynologyClient

    public init(client: SynologyClient) { self.client = client }

    private func version() async throws -> Int {
        guard let descriptor = try await client.descriptor(for: SynologyAPI.fileStationExtract),
              let version = descriptor.version(preferred: 1...2) else {
            throw SynologyError.apiUnavailable(SynologyAPI.fileStationExtract)
        }
        return version
    }

    /// Lance l'extraction et renvoie l'identifiant de la tâche d'extraction.
    /// - Parameters:
    ///   - archivePath: chemin DSM complet (`/video/Film.part1.rar`).
    ///   - destinationFolder: dossier où extraire ; par défaut celui de l'archive.
    ///   - createSubfolder: extraire dans un sous-dossier portant le nom de l'archive.
    public func start(
        archivePath: String,
        destinationFolder: String? = nil,
        password: String? = nil,
        createSubfolder: Bool = true,
        overwrite: Bool = false
    ) async throws -> String {
        let folder = destinationFolder ?? Self.parentFolder(of: archivePath)
        var parameters: [(String, String)] = [
            ("file_path", archivePath),
            ("dest_folder_path", folder),
            ("overwrite", overwrite ? "true" : "false"),
            ("keep_dir", "true"),
            ("create_subfolder", createSubfolder ? "true" : "false"),
            ("codepage", "fre"),
        ]
        if let password, !password.isEmpty { parameters.append(("password", password)) }
        let data = try await client.call(api: SynologyAPI.fileStationExtract, version: try await version(), method: "start", parameters: parameters)
        struct Payload: Decodable { var taskid: String }
        do {
            return try JSONDecoder().decode(Payload.self, from: data).taskid
        } catch {
            throw SynologyError.invalidResponse
        }
    }

    public func status(taskID: String) async throws -> Status {
        let data = try await client.call(
            api: SynologyAPI.fileStationExtract, version: try await version(), method: "status",
            parameters: [("taskid", taskID)]
        )
        struct Payload: Decodable {
            var finished: Bool?
            var progress: Double?
            var dest_folder_path: String?
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        return Status(finished: payload.finished ?? false, progress: payload.progress ?? 0, destination: payload.dest_folder_path)
    }

    // MARK: Outils

    static func parentFolder(of path: String) -> String {
        let components = path.split(separator: "/")
        guard components.count > 1 else { return "/" }
        return "/" + components.dropLast().joined(separator: "/")
    }

    /// Chemin DSM du fichier téléchargé par une tâche (`destination` + titre).
    public static func archivePath(for task: DownloadTask) -> String? {
        guard let destination = task.destination, !destination.isEmpty else { return nil }
        return "/" + NASConfiguration.normalizeDestination(destination) + "/" + task.title
    }

    /// Le fichier est-il une archive à extraire ? Pour les RAR multi-parties,
    /// seule la première partie compte (sinon on extrairait plusieurs fois).
    public static func isExtractableArchive(_ fileName: String) -> Bool {
        let name = fileName.lowercased()
        if let match = name.range(of: #"\.part(\d+)\.rar$"#, options: .regularExpression) {
            let number = name[match].filter(\.isNumber)
            return Int(number) == 1
        }
        if name.range(of: #"\.r\d{2}$"#, options: .regularExpression) != nil { return false }
        if name.range(of: #"\.(7z|zip)\.\d{3}$"#, options: .regularExpression) != nil { return name.hasSuffix(".001") }
        let extensions = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "xz", "txz"]
        return extensions.contains((name as NSString).pathExtension)
    }
}

/// Erreurs propres à FileStation.Extract (codes 1400+).
public extension SynologyError {
    static func isWrongArchivePassword(_ error: Error) -> Bool {
        if case let .api(code, api)? = error as? SynologyError, api == SynologyAPI.fileStationExtract {
            return code == 1403
        }
        return false
    }
}

public extension ExtractionService {
    /// Nom commun aux parties d'une archive découpée (`Film.part2.rar` → `film`), sinon `nil`.
    static func multipartBaseName(_ fileName: String) -> String? {
        let name = fileName.lowercased()
        for pattern in [#"\.part\d+\.rar$"#, #"\.r\d{2}$"#, #"\.rar$"#, #"\.(7z|zip)\.\d{3}$"#] {
            if let range = name.range(of: pattern, options: .regularExpression) {
                return String(name[..<range.lowerBound])
            }
        }
        return nil
    }

    /// Toutes les parties d'une archive découpée sont-elles téléchargées ?
    /// (Download Station crée une tâche par partie ; extraire trop tôt échouerait.)
    static func allPartsFinished(of task: DownloadTask, among tasks: [DownloadTask]) -> Bool {
        guard let base = multipartBaseName(task.title) else { return true }
        let siblings = tasks.filter { multipartBaseName($0.title) == base && $0.destination == task.destination }
        return siblings.allSatisfy { $0.status.isComplete }
    }
}

public extension NASConnection {
    /// Extrait l'archive d'une tâche terminée, en essayant chaque mot de passe fourni
    /// (d'abord sans mot de passe). Renvoie l'identifiant de la tâche d'extraction.
    func extract(task: DownloadTask, passwords: [String] = [], createSubfolder: Bool = true) async throws -> String {
        guard let path = ExtractionService.archivePath(for: task) else { throw SynologyError.destinationMissing }
        return try await withSession(idempotent: false) { session in
            let service = ExtractionService(client: session.client)
            var lastError: Error = SynologyError.invalidResponse
            for password in [nil] + passwords.map(Optional.some) {
                do {
                    return try await service.start(archivePath: path, password: password, createSubfolder: createSubfolder)
                } catch where SynologyError.isWrongArchivePassword(error) {
                    lastError = error
                }
            }
            throw lastError
        }
    }

    func extractionStatus(taskID: String) async throws -> ExtractionService.Status {
        try await withSession { try await ExtractionService(client: $0.client).status(taskID: taskID) }
    }
}
