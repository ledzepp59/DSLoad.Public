import Foundation

/// Déplacement de fichiers sur le NAS (`SYNO.FileStation.CopyMove`), pour ranger
/// un téléchargement terminé selon les règles.
public struct CopyMoveService: Sendable {
    public let client: SynologyClient

    public init(client: SynologyClient) { self.client = client }

    /// Lance le déplacement ; renvoie l'identifiant de la tâche asynchrone.
    public func move(path: String, toFolder folder: String, overwrite: Bool = false) async throws -> String {
        guard let descriptor = try await client.descriptor(for: SynologyAPI.fileStationCopyMove),
              let version = descriptor.version(preferred: 1...3) else {
            throw SynologyError.apiUnavailable(SynologyAPI.fileStationCopyMove)
        }
        let data = try await client.call(
            api: SynologyAPI.fileStationCopyMove, version: version, method: "start",
            parameters: [
                ("path", path),
                ("dest_folder_path", folder.hasPrefix("/") ? folder : "/" + folder),
                ("overwrite", overwrite ? "true" : "false"),
                ("remove_src", "true"),
            ]
        )
        struct Payload: Decodable { var taskid: String }
        do {
            return try JSONDecoder().decode(Payload.self, from: data).taskid
        } catch {
            throw SynologyError.invalidResponse
        }
    }

    public func isFinished(taskID: String) async throws -> Bool {
        guard let descriptor = try await client.descriptor(for: SynologyAPI.fileStationCopyMove),
              let version = descriptor.version(preferred: 1...3) else {
            throw SynologyError.apiUnavailable(SynologyAPI.fileStationCopyMove)
        }
        let data = try await client.call(api: SynologyAPI.fileStationCopyMove, version: version, method: "status", parameters: [("taskid", taskID)])
        struct Payload: Decodable { var finished: Bool? }
        return try JSONDecoder().decode(Payload.self, from: data).finished ?? false
    }
}

public extension NASConnection {
    /// Déplace le fichier d'une tâche terminée et attend la fin du déplacement (5 min max).
    /// Renvoie la tâche mise à jour (nouvelle destination) pour enchaîner sur l'extraction.
    func relocate(task: DownloadTask, to folder: String) async throws -> DownloadTask {
        guard let path = ExtractionService.archivePath(for: task) else { throw SynologyError.destinationMissing }
        let id = try await withSession(idempotent: false) { try await CopyMoveService(client: $0.client).move(path: path, toFolder: folder) }
        for _ in 0..<300 {
            let finished = try await withSession { try await CopyMoveService(client: $0.client).isFinished(taskID: id) }
            if finished {
                var moved = task
                moved.destination = folder
                return moved
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw SynologyError.operationTimedOut
    }
}
