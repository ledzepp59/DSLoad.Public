import Foundation

/// Opérations Download Station au-dessus d'un `SynologyClient` déjà authentifié.
/// Utilise `SYNO.DownloadStation2.Task` (DSM 7) et se replie sur
/// `SYNO.DownloadStation.Task` (DSM 6, ou si DS2 refuse l'opération).
public struct DownloadStationService: Sendable {
    public let client: SynologyClient

    public init(client: SynologyClient) { self.client = client }

    private enum Flavor { case v2(Int), v1(Int) }

    private func flavor() async throws -> Flavor {
        if let descriptor = try await client.descriptor(for: SynologyAPI.downloadStation2Task),
           let version = descriptor.version(preferred: 1...2) {
            return .v2(version)
        }
        if let descriptor = try await client.descriptor(for: SynologyAPI.downloadStationTask),
           let version = descriptor.version(preferred: 1...3) {
            return .v1(version)
        }
        throw SynologyError.apiUnavailable("Download Station")
    }

    private func legacyVersion() async throws -> Int {
        guard let descriptor = try await client.descriptor(for: SynologyAPI.downloadStationTask),
              let version = descriptor.version(preferred: 1...3) else {
            throw SynologyError.apiUnavailable(SynologyAPI.downloadStationTask)
        }
        return version
    }

    // MARK: Création

    /// Crée une tâche par lien. `destination` : dossier partagé sans « / » initial ; vide = défaut.
    public func createTasks(urls: [String], destination: String) async throws {
        guard !urls.isEmpty else { return }
        let destination = NASConfiguration.normalizeDestination(destination)
        switch try await flavor() {
        case let .v2(version):
            do {
                // DS2 attend des valeurs encodées en JSON.
                var parameters: [(String, String)] = [
                    ("type", Self.json("url")),
                    ("url", Self.json(urls)),
                    ("create_list", "false"),
                ]
                // Sans dossier précisé, Download Station utilise son dossier par défaut.
                if !destination.isEmpty { parameters.append(("destination", Self.json(destination))) }
                _ = try await client.call(api: SynologyAPI.downloadStation2Task, version: version, method: "create", parameters: parameters)
            } catch let error as SynologyError where Self.shouldFallBack(error) {
                try await createLegacy(urls: urls, destination: destination, version: legacyVersion())
            }
        case let .v1(version):
            try await createLegacy(urls: urls, destination: destination, version: version)
        }
    }

    private func createLegacy(urls: [String], destination: String, version: Int) async throws {
        var parameters: [(String, String)] = [("uri", urls.joined(separator: ","))]
        if !destination.isEmpty { parameters.append(("destination", destination)) }
        _ = try await client.call(api: SynologyAPI.downloadStationTask, version: version, method: "create", parameters: parameters)
    }

    // MARK: Liste

    public func listTasks() async throws -> [DownloadTask] {
        switch try await flavor() {
        case let .v2(version):
            do {
                let data = try await client.call(
                    api: SynologyAPI.downloadStation2Task, version: version, method: "list",
                    parameters: [("offset", "0"), ("limit", "-1"), ("additional", Self.json(["detail", "transfer"]))]
                )
                return try Self.decodeTasks(data)
            } catch let error as SynologyError where Self.shouldFallBack(error) {
                return try await listLegacy(version: legacyVersion())
            }
        case let .v1(version):
            return try await listLegacy(version: version)
        }
    }

    private func listLegacy(version: Int) async throws -> [DownloadTask] {
        let data = try await client.call(
            api: SynologyAPI.downloadStationTask, version: version, method: "list",
            parameters: [("offset", "0"), ("limit", "-1"), ("additional", "detail,transfer")]
        )
        return try Self.decodeTasks(data)
    }

    // MARK: Actions

    public enum Action: String, Sendable { case pause, resume, delete }

    public func perform(_ action: Action, ids: [String]) async throws {
        guard !ids.isEmpty else { return }
        switch try await flavor() {
        case let .v2(version):
            do {
                var parameters: [(String, String)] = [("id", Self.json(ids))]
                if action == .delete { parameters.append(("force_complete", "false")) }
                _ = try await client.call(api: SynologyAPI.downloadStation2Task, version: version, method: action.rawValue, parameters: parameters)
            } catch let error as SynologyError where Self.shouldFallBack(error) {
                try await performLegacy(action, ids: ids, version: legacyVersion())
            }
        case let .v1(version):
            try await performLegacy(action, ids: ids, version: version)
        }
    }

    private func performLegacy(_ action: Action, ids: [String], version: Int) async throws {
        var parameters: [(String, String)] = [("id", ids.joined(separator: ","))]
        if action == .delete { parameters.append(("force_complete", "false")) }
        _ = try await client.call(api: SynologyAPI.downloadStationTask, version: version, method: action.rawValue, parameters: parameters)
    }

    // MARK: Outils

    /// Erreurs « paramètre / méthode / version non supportés » : on retente avec l'ancienne API.
    static func shouldFallBack(_ error: SynologyError) -> Bool {
        switch error {
        case .apiUnavailable: true
        case let .api(code, _): code == 101 || code == 120
        default: false
        }
    }

    static func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(value), let string = String(data: data, encoding: .utf8) else { return "" }
        return string
    }

    static func decodeTasks(_ data: Data) throws -> [DownloadTask] {
        let payload: TaskListPayload
        do {
            payload = try JSONDecoder().decode(TaskListPayload.self, from: data)
        } catch {
            throw SynologyError.unexpectedFormat("liste des tâches illisible")
        }
        // DSM annonce des tâches que l'on ne sait pas lire : mieux vaut le dire que d'afficher une liste vide.
        if payload.tasks.isEmpty, payload.undecodable > 0 || (payload.declaredTotal ?? 0) > 0 {
            let keys = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?.keys.sorted().joined(separator: ", ") ?? "?"
            throw SynologyError.unexpectedFormat("\(payload.declaredTotal ?? Int64(payload.undecodable)) tâche(s) annoncée(s) mais illisible(s) (clés : \(keys))")
        }
        return payload.tasks.map(\.model)
    }
}

// MARK: - Décodage tolérant (DSM renvoie parfois des nombres sous forme de chaînes)

struct FlexibleInt: Decodable {
    var value: Int64

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let int = try? container.decode(Int64.self) { value = int }
        else if let double = try? container.decode(Double.self) { value = Int64(double) }
        else if let string = try? container.decode(String.self), let int = Int64(string) { value = int }
        else { value = 0 }
    }
}

/// Liste de tâches. DSM 6 (`SYNO.DownloadStation.Task`) renvoie `tasks` ; DSM 7
/// (`SYNO.DownloadStation2.Task`) renvoie `task`. Une tâche illisible est ignorée sans
/// faire disparaître les autres.
struct TaskListPayload: Decodable {
    var tasks: [RawTask] = []
    var undecodable = 0
    var declaredTotal: Int64?

    private struct Skip: Decodable {
        init(from decoder: Decoder) throws {}
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        declaredTotal = try? container.decodeIfPresent(FlexibleInt.self, forKey: .total)?.value
        for key in [CodingKeys.tasks, .task] where container.contains(key) {
            guard var list = try? container.nestedUnkeyedContainer(forKey: key) else { continue }
            while !list.isAtEnd {
                if let task = try? list.decode(RawTask.self) {
                    tasks.append(task)
                } else {
                    undecodable += 1
                    _ = try? list.decode(Skip.self)
                }
            }
        }
    }

    enum CodingKeys: String, CodingKey { case tasks, task, total }
}

struct RawTask: Decodable {
    struct Status: Decodable {
        var model: DownloadTask.Status
        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let code = try? container.decode(Int.self) { model = .init(code: code) }
            else if let string = try? container.decode(String.self) { model = .init(legacy: string) }
            else { model = .unknown }
        }
    }

    struct Additional: Decodable {
        struct Detail: Decodable {
            var destination: String?
            var uri: String?
            var create_time: FlexibleInt?
        }
        struct Transfer: Decodable {
            var size_downloaded: FlexibleInt?
            var speed_download: FlexibleInt?
        }
        var detail: Detail?
        var transfer: Transfer?
    }

    var id: String
    var title: String?
    var size: FlexibleInt?
    var status: Status?
    var status_extra: StatusExtra?
    var additional: Additional?

    struct StatusExtra: Decodable {
        var error_detail: String?
    }

    var model: DownloadTask {
        let created = additional?.detail?.create_time.map { Date(timeIntervalSince1970: TimeInterval($0.value)) }
        return DownloadTask(
            id: id,
            title: title ?? id,
            status: status?.model ?? .unknown,
            statusDetail: status_extra?.error_detail,
            size: size?.value ?? 0,
            downloaded: additional?.transfer?.size_downloaded?.value ?? 0,
            downloadSpeed: additional?.transfer?.speed_download?.value ?? 0,
            destination: additional?.detail?.destination,
            uri: additional?.detail?.uri,
            createdAt: created.flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
        )
    }
}
