import Foundation

/// DSM simulé pour le mode démo (lancement avec `-DSLoadDemo YES`) : permet de découvrir
/// l'app sans NAS, et de réaliser des captures d'écran automatiques. Les téléchargements
/// progressent en temps réel, et l'on peut en ajouter, mettre en pause, extraire…
public final class DemoNAS: HTTPTransport, @unchecked Sendable {
    struct DemoTask {
        var id: String
        var title: String
        var size: Int64
        var downloaded: Int64
        var speed: Int64
        var status: Int
        var destination: String
        var uri: String
        var created: Date
        var errorDetail: String?
    }

    private let lock = NSLock()
    private var tasks: [DemoTask]
    private var lastTick: Date
    private let model: String
    private let folders: [String: [String]]
    private var nextID = 100

    public init(model: String, scenario: Int = 0, now: Date = Date()) {
        self.model = model
        self.lastTick = now
        self.folders = [
            "/": ["video", "music", "downloads", "Logiciels"],
            "/video": ["Films", "Séries", "Documentaires"],
            "/music": ["Albums", "Live"],
        ]
        let hour: TimeInterval = 3600
        switch scenario {
        case 0:
            tasks = [
                DemoTask(id: "dbid_1", title: "Dune.Part.Two.2024.2160p.HDR.mkv", size: 31_400_000_000, downloaded: 21_350_000_000,
                     speed: 42_000_000, status: 2, destination: "video/Films", uri: "https://1fichier.com/?k3j9d8x2m1", created: now - 0.6 * hour),
                DemoTask(id: "dbid_2", title: "The.Bear.S03E04.1080p.WEB.mkv", size: 2_350_000_000, downloaded: 610_000_000,
                     speed: 18_500_000, status: 2, destination: "video/Séries", uri: "https://1fichier.com/?b7q2w0p4z9", created: now - 0.2 * hour),
                DemoTask(id: "dbid_3", title: "Pink.Floyd.Live.at.Pompeii.flac.part1.rar", size: 4_000_000_000, downloaded: 0,
                     speed: 0, status: 1, destination: "music/Live", uri: "https://1fichier.com/?p1nkf10yd", created: now - 0.1 * hour),
                DemoTask(id: "dbid_4", title: "ubuntu-26.04-desktop-amd64.iso", size: 6_100_000_000, downloaded: 6_100_000_000,
                     speed: 0, status: 5, destination: "Logiciels", uri: "https://releases.ubuntu.com/26.04/ubuntu-26.04-desktop-amd64.iso", created: now - 5 * hour),
                DemoTask(id: "dbid_5", title: "Documentaire.Arte.2025.mp4", size: 1_800_000_000, downloaded: 1_800_000_000,
                     speed: 0, status: 5, destination: "video/Documentaires", uri: "https://1fichier.com/?arte2025", created: now - 26 * hour),
            ]
        case 1:
            tasks = [
                DemoTask(id: "dbid_11", title: "Archives.Photos.2019.zip", size: 12_000_000_000, downloaded: 3_100_000_000,
                     speed: 9_800_000, status: 2, destination: "downloads", uri: "https://1fichier.com/?ph0t0s", created: now - 1.5 * hour),
                DemoTask(id: "dbid_12", title: "Backup.Mac.sparsebundle.tar", size: 48_000_000_000, downloaded: 9_000_000_000,
                     speed: 0, status: 3, destination: "downloads", uri: "https://example.org/backup.tar", created: now - 3 * hour),
            ]
        default:
            tasks = [
                DemoTask(id: "dbid_21", title: "Album.Daft.Punk.RAM.flac.zip", size: 1_200_000_000, downloaded: 1_200_000_000,
                     speed: 0, status: 5, destination: "music/Albums", uri: "https://1fichier.com/?ram10", created: now - 2 * hour),
                DemoTask(id: "dbid_22", title: "Lien.expire.mkv", size: 0, downloaded: 0, speed: 0, status: 101,
                     destination: "video", uri: "https://1fichier.com/?expired", created: now - 4 * hour, errorDetail: "broken_link"),
            ]
        }
    }

    // MARK: HTTPTransport

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        try await Task.sleep(nanoseconds: 60_000_000) // un soupçon de latence réseau
        let query: String
        if request.method == .post, let body = request.body {
            query = String(decoding: body, as: UTF8.self)
        } else {
            query = request.url.query ?? ""
        }
        var parameters: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            parameters[parts[0]] = parts.count > 1 ? parts[1] : ""
        }
        let body = respond(api: parameters["api"] ?? "", method: parameters["method"] ?? "", parameters: parameters)
        return HTTPResponse(statusCode: 200, body: Data(body.utf8))
    }

    private func respond(api: String, method: String, parameters: [String: String]) -> String {
        lock.lock(); defer { lock.unlock() }
        advance(to: Date())
        switch (api, method) {
        case (SynologyAPI.info, _):
            let apis = [SynologyAPI.auth: 7, SynologyAPI.downloadStation2Task: 2, SynologyAPI.downloadStationTask: 3,
                        SynologyAPI.fileStationList: 2, SynologyAPI.fileStationExtract: 2, SynologyAPI.fileStationCopyMove: 3,
                        SynologyAPI.dsmInfo: 2]
            let entries = apis.map { #""\#($0.key)":{"path":"entry.cgi","minVersion":1,"maxVersion":\#($0.value)}"# }
            return #"{"success":true,"data":{\#(entries.joined(separator: ","))}}"#
        case (SynologyAPI.auth, "login"):
            return #"{"success":true,"data":{"sid":"DEMO","did":"DEMO-DEVICE"}}"#
        case (SynologyAPI.dsmInfo, _):
            return #"{"success":true,"data":{"model":"\#(model)","version_string":"DSM 7.2.2-72806 Update 4","temperature":\#(38 + model.count % 7)}}"#
        case (SynologyAPI.downloadStation2Task, "list"), (SynologyAPI.downloadStationTask, "list"):
            return #"{"success":true,"data":{"tasks":[\#(tasks.map(json).joined(separator: ","))],"total":\#(tasks.count)}}"#
        case (_, "create"):
            let raw = parameters["url"] ?? parameters["uri"] ?? ""
            let destination = (parameters["destination"] ?? "downloads").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            for link in LinkExtractor.links(in: raw) {
                nextID += 1
                let name = link.lastPathComponent.isEmpty || link.lastPathComponent == "/" ? "Fichier \(nextID).bin" : link.lastPathComponent
                tasks.insert(DemoTask(id: "dbid_\(nextID)", title: name, size: 3_000_000_000, downloaded: 0, speed: 25_000_000,
                                  status: 2, destination: destination.isEmpty ? "downloads" : destination, uri: link.absoluteString, created: Date()), at: 0)
            }
            return #"{"success":true,"data":{}}"#
        case (_, "pause"), (_, "resume"), (_, "delete"):
            let ids = Set((parameters["id"] ?? "").components(separatedBy: CharacterSet(charactersIn: "[]\", ")).filter { !$0.isEmpty })
            for index in tasks.indices where ids.contains(tasks[index].id) {
                if method == "pause", tasks[index].status <= 2 { tasks[index].status = 3 }
                if method == "resume", tasks[index].status == 3 || tasks[index].status >= 100 {
                    tasks[index].status = 2
                    tasks[index].speed = max(tasks[index].speed, 15_000_000)
                    tasks[index].errorDetail = nil
                    if tasks[index].size == 0 { tasks[index].size = 1_500_000_000 }
                }
            }
            if method == "delete" { tasks.removeAll { ids.contains($0.id) } }
            return #"{"success":true,"data":{}}"#
        case (SynologyAPI.fileStationList, "list_share"):
            return folderList(for: "/", key: "shares")
        case (SynologyAPI.fileStationList, "list"):
            return folderList(for: parameters["folder_path"] ?? "/", key: "files")
        case (SynologyAPI.fileStationExtract, "start"), (SynologyAPI.fileStationCopyMove, "start"):
            return #"{"success":true,"data":{"taskid":"DEMO-JOB"}}"#
        case (SynologyAPI.fileStationExtract, "status"), (SynologyAPI.fileStationCopyMove, "status"):
            return #"{"success":true,"data":{"finished":true,"progress":1}}"#
        case (SynologyAPI.auth, _):
            return #"{"success":true}"#
        default:
            return #"{"success":false,"error":{"code":103}}"#
        }
    }

    /// Fait progresser les téléchargements depuis le dernier relevé ; la tâche en attente
    /// démarre quand une place se libère.
    private func advance(to now: Date) {
        let elapsed = now.timeIntervalSince(lastTick)
        guard elapsed > 0 else { return }
        lastTick = now
        for index in tasks.indices where tasks[index].status == 2 {
            // Débit légèrement fluctuant, pour un rendu vivant.
            let jitter = 1 + 0.08 * sin(now.timeIntervalSince1970 / 3 + Double(index))
            tasks[index].downloaded = min(tasks[index].size, tasks[index].downloaded + Int64(Double(tasks[index].speed) * elapsed * jitter))
            if tasks[index].downloaded >= tasks[index].size {
                tasks[index].status = 5
                tasks[index].speed = 0
            }
        }
        let downloading = tasks.filter { $0.status == 2 }.count
        if downloading < 2, let waiting = tasks.firstIndex(where: { $0.status == 1 }) {
            tasks[waiting].status = 2
            tasks[waiting].speed = 22_000_000
        }
    }

    private func json(_ task: DemoTask) -> String {
        let speed = task.status == 2 ? task.speed : 0
        let extra = task.errorDetail.map { #","status_extra":{"error_detail":"\#($0)"}"# } ?? ""
        return #"{"id":"\#(task.id)","title":"\#(escape(task.title))","size":\#(task.size),"status":\#(task.status),"type":"https"\#(extra),"additional":{"detail":{"destination":"\#(escape(task.destination))","uri":"\#(escape(task.uri))","create_time":\#(Int(task.created.timeIntervalSince1970))},"transfer":{"size_downloaded":\#(task.downloaded),"speed_download":\#(speed)}}}"#
    }

    private func folderList(for path: String, key: String) -> String {
        let names = folders[path] ?? []
        let base = path == "/" ? "" : path
        let items = names.map { #"{"name":"\#(escape($0))","path":"\#(escape(base + "/" + $0))","isdir":true}"# }
        return #"{"success":true,"data":{"\#(key)":[\#(items.joined(separator: ","))]}}"#
    }

    private func escape(_ string: String) -> String {
        string.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// Configuration du mode démo : trois NAS fictifs reprenant vos modèles.
public enum DemoEnvironment {
    public static let nasList: [(NASConfiguration, model: String, scenario: Int)] = [
        (NASConfiguration(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Bureau", account: "admin",
                          endpoints: [NASEndpoint(kind: .local, host: "nas1.demo"), NASEndpoint(kind: .remote, host: "monnas.synology.me")],
                          defaultDestination: "downloads"), "DS1621+", 0),
        (NASConfiguration(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!, name: "Salon", account: "admin",
                          endpoints: [NASEndpoint(kind: .local, host: "nas3.demo")], defaultDestination: "downloads"), "DS418", 1),
        (NASConfiguration(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, name: "Grenier", account: "admin",
                          endpoints: [NASEndpoint(kind: .local, host: "nas2.demo")], defaultDestination: "downloads"), "DS418play", 2),
    ]

    public static func settings() -> AppSettings {
        var settings = AppSettings(nasList: nasList.map(\.0), defaultNASID: nasList[0].0.id)
        settings.rulesEnabled = true
        settings.autoExtract = true
        return settings
    }

    public static func secrets() -> InMemorySecretStore {
        var values: [SecretKey: String] = [:]
        for entry in nasList {
            values[.password(nas: entry.0.id)] = "demo"
            values[.deviceToken(nas: entry.0.id)] = "DEMO-DEVICE"
        }
        return InMemorySecretStore(values)
    }

    /// Un faux NAS par NAS configuré (conservé d'un appel à l'autre).
    public static func transports() -> [UUID: DemoNAS] {
        Dictionary(uniqueKeysWithValues: nasList.map { ($0.0.id, DemoNAS(model: $0.model, scenario: $0.scenario)) })
    }
}
