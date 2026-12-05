import XCTest
@testable import DSLoadKit

final class FeatureTests: XCTestCase {
    // MARK: Règles de rangement

    func testRoutingRules() {
        let nas = UUID()
        let rules = [
            RoutingRule(name: "Off", isEnabled: false, conditions: [.host("1fichier")], destination: "nope"),
            RoutingRule(name: "Séries", conditions: [.tvEpisode], destination: "/video/Séries/"),
            RoutingRule(name: "Films 1f", conditions: [.host("1fichier"), .fileExtension([".MKV", "mp4"])], nasID: nas, destination: "video/Films"),
            RoutingRule(name: "Mot-clé", conditions: [.keyword("Évasion")], destination: "docs"),
            RoutingRule(name: "Regex", conditions: [.pattern(#"^linux-.*\.iso$"#)], destination: "iso"),
        ]
        let link = URL(string: "https://1fichier.com/?abc")!

        XCTAssertEqual(Router.route(url: link, fileName: "Show.S02E05.1080p.mkv", rules: rules).destination, "video/Séries")
        let film = Router.route(url: link, fileName: "Film.2024.mkv", rules: rules)
        XCTAssertEqual(film.destination, "video/Films")
        XCTAssertEqual(film.nasID, nas)
        XCTAssertEqual(Router.route(url: link, fileName: "la grande evasion.pdf", rules: rules).destination, "docs")
        XCTAssertEqual(Router.route(url: URL(string: "https://x.org/linux-6.iso")!, rules: rules).destination, "iso")
        XCTAssertNil(Router.route(url: link, fileName: "notes.txt", rules: rules).rule)
        // « 1x02 » est un épisode, « 1920x1080 » non.
        XCTAssertTrue(RoutingRule.Condition.tvEpisode.matches(url: link, fileName: "Show 1x02.avi"))
        XCTAssertFalse(RoutingRule.Condition.tvEpisode.matches(url: link, fileName: "wallpaper-1920x1080.jpg"))
    }

    func testRulesAreCodable() throws {
        let rules = Router.suggestedRules()
        let data = try JSONEncoder().encode(rules)
        XCTAssertEqual(try JSONDecoder().decode([RoutingRule].self, from: data), rules)
    }

    // MARK: Notifications

    func testChangeDetector() {
        var detector = TaskChangeDetector()
        let downloading = DownloadTask(id: "1", title: "A", status: .downloading)
        let other = DownloadTask(id: "2", title: "B", status: .waiting)
        XCTAssertEqual(detector.update(with: [downloading, other]), [])

        var done = downloading
        done.status = .finished
        var failed = other
        failed.status = .error
        let added = DownloadTask(id: "3", title: "C", status: .waiting)
        XCTAssertEqual(detector.update(with: [done, failed, added]), [.completed(done), .failed(failed), .added(added)])
        XCTAssertEqual(detector.update(with: [done, failed, added]), [])
    }

    // MARK: Instantané pour les widgets

    func testSnapshot() throws {
        let tasks = [
            DownloadTask(id: "1", title: "Fini", status: .finished, size: 10, downloaded: 10),
            DownloadTask(id: "2", title: "Lent", status: .downloading, size: 100, downloaded: 10, downloadSpeed: 1000),
            DownloadTask(id: "3", title: "Rapide", status: .downloading, size: 100, downloaded: 90, downloadSpeed: 3000),
        ]
        let snapshot = DownloadsSnapshot.make(from: [(nasName: "Bureau", tasks: tasks)], date: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(snapshot.items.map(\.title), ["Rapide", "Lent", "Fini"])
        XCTAssertEqual(snapshot.totalSpeed, 4000)
        XCTAssertEqual(snapshot.overallProgress ?? 0, 0.5, accuracy: 0.001)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try snapshot.write(to: directory)
        XCTAssertEqual(DownloadsSnapshot.read(from: directory), snapshot)
        XCTAssertEqual(DownloadsSnapshot.read(from: directory.appendingPathComponent("absent")), .empty)
    }

    // MARK: Mise en forme

    func testFormatting() {
        XCTAssertEqual(Formatting.bytes(512), "512 o")
        XCTAssertEqual(Formatting.bytes(1_234_567), "1,2 Mo")
        XCTAssertEqual(Formatting.bytes(45_600_000_000), "46 Go")
        XCTAssertEqual(Formatting.speed(3_400_000), "3,4 Mo/s")
        XCTAssertEqual(Formatting.duration(42), "42 s")
        XCTAssertEqual(Formatting.duration(150), "2 min")
        XCTAssertEqual(Formatting.duration(3 * 3600 + 5 * 60), "3 h 05")
        XCTAssertEqual(Formatting.duration(50 * 3600), "2 j 2 h")
        XCTAssertEqual(Formatting.percent(0.256), "25 %")
    }

    // MARK: Extraction d'archives

    func testArchiveDetection() {
        XCTAssertTrue(ExtractionService.isExtractableArchive("Film.zip"))
        XCTAssertTrue(ExtractionService.isExtractableArchive("Film.part1.rar"))
        XCTAssertTrue(ExtractionService.isExtractableArchive("Film.part01.rar"))
        XCTAssertFalse(ExtractionService.isExtractableArchive("Film.part2.rar"))
        XCTAssertFalse(ExtractionService.isExtractableArchive("Film.r01"))
        XCTAssertTrue(ExtractionService.isExtractableArchive("Film.7z.001"))
        XCTAssertFalse(ExtractionService.isExtractableArchive("Film.7z.002"))
        XCTAssertTrue(ExtractionService.isExtractableArchive("backup.tar.gz"))
        XCTAssertFalse(ExtractionService.isExtractableArchive("Film.mkv"))
    }

    func testArchivePath() {
        let task = DownloadTask(id: "1", title: "Film.zip", status: .finished, destination: "video/Films")
        XCTAssertEqual(ExtractionService.archivePath(for: task), "/video/Films/Film.zip")
        XCTAssertEqual(ExtractionService.parentFolder(of: "/video/Films/Film.zip"), "/video/Films")
        XCTAssertNil(ExtractionService.archivePath(for: DownloadTask(id: "2", title: "x.zip", status: .finished)))
    }

    func testExtractionTriesPasswords() async throws {
        let nas = ExtractNAS()
        let configuration = NASConfiguration(name: "NAS", account: "a", endpoints: [NASEndpoint(kind: .local, host: "nas")])
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OK"]),
            deviceName: "Test", transportFactory: { _, _ in nas }, otpProvider: { _, _ in nil }
        )
        let task = DownloadTask(id: "1", title: "Archive.part1.rar", status: .finished, destination: "downloads")
        let id = try await connection.extract(task: task, passwords: ["faux", "bon"])
        XCTAssertEqual(id, "EXTRACT-1")
        let attempts = nas.calls.filter { $0.method == "start" }
        XCTAssertEqual(attempts.map { $0.parameters["password"] }, [nil, "faux", "bon"])
        XCTAssertEqual(attempts.last?.parameters["file_path"], "/downloads/Archive.part1.rar")
        XCTAssertEqual(attempts.last?.parameters["dest_folder_path"], "/downloads")
    }

    // MARK: Dossiers

    func testSharedFolders() async throws {
        let nas = MockNAS()
        let client = SynologyClient(baseURL: URL(string: "https://nas:5001")!, transport: nas)
        _ = try await client.login(account: "a", password: "secret", deviceToken: "DID-OK", deviceName: "x")
        nas.tasksJSON = #"{"shares":[{"name":"video","path":"/video","isdir":true}],"files":[{"name":"Films","path":"/video/Films"}]}"#
        let service = FileStationService(client: client)
        // Le faux NAS ne connaît pas FileStation : l'API doit être signalée absente.
        do {
            _ = try await service.sharedFolders()
            XCTFail()
        } catch {
            XCTAssertEqual(error as? SynologyError, .apiUnavailable(SynologyAPI.fileStationList))
        }
    }

    // MARK: 1fichier

    func testOneFichierInfo() async throws {
        struct Fake: HTTPTransport {
            let status: Int
            let body: String
            func send(_ request: HTTPRequest) async throws -> HTTPResponse {
                XCTAssertEqual(request.headers["Authorization"], "Bearer KEY")
                return HTTPResponse(statusCode: status, body: Data(body.utf8))
            }
        }
        let link = URL(string: "https://1fichier.com/?abc")!
        let ok = OneFichierAPI(apiKey: "KEY", transport: Fake(status: 200, body: #"{"url":"https://1fichier.com/?abc","filename":"Film.mkv","size":"123456"}"#))
        let info = try await ok.info(for: link)
        XCTAssertEqual(info.filename, "Film.mkv")
        XCTAssertEqual(info.size, 123_456)

        let dead = OneFichierAPI(apiKey: "KEY", transport: Fake(status: 200, body: #"{"status":"KO","message":"Resource not found #469"}"#))
        do {
            _ = try await dead.info(for: link)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? OneFichierAPI.InfoError, .notFound)
        }
    }
}

/// Faux NAS avec FileStation.Extract : n'accepte que le mot de passe « bon ».
final class ExtractNAS: HTTPTransport, @unchecked Sendable {
    let base = MockNAS()
    var calls: [MockNAS.Call] { base.calls }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let response = try await base.send(request)
        guard let call = base.calls.last else { return response }
        switch (call.api, call.method) {
        case ("SYNO.API.Info", _):
            var object = try JSONSerialization.jsonObject(with: response.body) as! [String: Any]
            var data = object["data"] as! [String: Any]
            data["SYNO.FileStation.Extract"] = ["path": "entry.cgi", "minVersion": 1, "maxVersion": 2]
            object["data"] = data
            return HTTPResponse(statusCode: 200, body: try JSONSerialization.data(withJSONObject: object))
        case ("SYNO.FileStation.Extract", "start"):
            let body = call.parameters["password"] == "bon"
                ? #"{"success":true,"data":{"taskid":"EXTRACT-1"}}"#
                : #"{"success":false,"error":{"code":1403}}"#
            return HTTPResponse(statusCode: 200, body: Data(body.utf8))
        default:
            return response
        }
    }
}

final class SettingsTests: XCTestCase {
    func testRoundTripAndTolerantDecoding() throws {
        let nas = NASConfiguration(name: "Bureau", account: "admin", endpoints: [NASEndpoint(kind: .local, host: "192.168.1.10")])
        var settings = AppSettings(nasList: [nas])
        settings.autoExtract = true
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("settings.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try settings.save(to: file)
        XCTAssertEqual(AppSettings.load(from: file), settings)

        // Les règles suggérées ont des identifiants aléatoires : on compare le reste.
        func normalized(_ value: AppSettings) -> AppSettings {
            var copy = value
            copy.rules = copy.rules.map { var rule = $0; rule.id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!; return rule }
            return copy
        }
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"nasList":[]}"#.utf8))
        XCTAssertEqual(normalized(old), normalized(AppSettings()))
        XCTAssertEqual(normalized(AppSettings.load(from: file.appendingPathExtension("absent"))), normalized(AppSettings()))
    }

    func testNASLookup() {
        let a = NASConfiguration(name: "Bureau", account: "x", endpoints: [])
        let b = NASConfiguration(name: "Grenier", account: "x", endpoints: [])
        let settings = AppSettings(nasList: [a, b], defaultNASID: b.id)
        XCTAssertEqual(settings.defaultNAS, b)
        XCTAssertEqual(settings.nas(matching: "grenier"), b)
        XCTAssertEqual(settings.nas(matching: a.id.uuidString), a)
        XCTAssertNil(settings.nas(matching: "inconnu"))
    }
}

final class DispatcherTests: XCTestCase {
    func testPlansGroupLinksByTarget() {
        let main = NASConfiguration(name: "Bureau", account: "a", endpoints: [], defaultDestination: "downloads")
        let backup = NASConfiguration(name: "Salon", account: "a", endpoints: [], defaultDestination: "dl")
        var settings = AppSettings(nasList: [main, backup], defaultNASID: main.id, rules: [
            RoutingRule(name: "Séries", conditions: [.tvEpisode], destination: "video/Séries"),
            RoutingRule(name: "ISO", conditions: [.fileExtension(["iso"])], nasID: backup.id, destination: "iso"),
        ])
        let a = URL(string: "https://1fichier.com/?a")!
        let b = URL(string: "https://1fichier.com/?b")!
        let iso = URL(string: "https://x.org/linux.iso")!
        let episode = URL(string: "https://x.org/Show.S01E01.mkv")!

        // Règles désactivées : tout part vers le NAS par défaut.
        XCTAssertEqual(LinkDispatcher.plan(urls: [a, b, iso], settings: settings), [
            DispatchPlan(nasID: main.id, destination: "downloads", urls: [a, b, iso]),
        ])

        settings.rulesEnabled = true
        XCTAssertEqual(LinkDispatcher.plan(urls: [a, iso, episode, b], settings: settings), [
            DispatchPlan(nasID: main.id, destination: "downloads", urls: [a, b]),
            DispatchPlan(nasID: backup.id, destination: "iso", urls: [iso], ruleName: "ISO"),
            DispatchPlan(nasID: main.id, destination: "video/Séries", urls: [episode], ruleName: "Séries"),
        ])

        // Le nom révélé par l'API 1fichier permet d'appliquer les règles.
        XCTAssertEqual(LinkDispatcher.plan(urls: [a], settings: settings, fileNames: [a: "Show.S02E03.mkv"]).first?.destination, "video/Séries")

        // Un dossier explicite l'emporte sur les règles.
        XCTAssertEqual(LinkDispatcher.plan(urls: [iso], settings: settings, nasID: main.id, destination: "/tmp/"), [
            DispatchPlan(nasID: main.id, destination: "tmp", urls: [iso]),
        ])
        XCTAssertEqual(LinkDispatcher.plan(urls: [a], settings: AppSettings()), [])
    }

    func testRelocationAfterDownload() {
        let nas = NASConfiguration(name: "Bureau", account: "a", endpoints: [], defaultDestination: "downloads")
        var settings = AppSettings(nasList: [nas], rules: [RoutingRule(name: "Films", conditions: [.fileExtension(["mkv"])], destination: "video/Films")])
        settings.rulesEnabled = true
        var task = DownloadTask(id: "1", title: "Film.mkv", status: .finished, destination: "downloads", uri: "https://1fichier.com/?a")
        XCTAssertEqual(LinkDispatcher.relocation(for: task, on: nas, settings: settings), "video/Films")
        task.destination = "video/Films"
        XCTAssertNil(LinkDispatcher.relocation(for: task, on: nas, settings: settings))
        task.destination = "downloads"
        task.title = "notes.txt"
        XCTAssertNil(LinkDispatcher.relocation(for: task, on: nas, settings: settings))
    }
}

final class SnapshotProjectionTests: XCTestCase {
    func testProjection() {
        let task = DownloadTask(id: "1", title: "A", status: .downloading, size: 1000, downloaded: 400, downloadSpeed: 10)
        let start = Date(timeIntervalSince1970: 0)
        let snapshot = DownloadsSnapshot.make(from: [(nasName: "NAS", tasks: [task])], date: start)
        XCTAssertEqual(snapshot.estimatedCompletion(), Date(timeIntervalSince1970: 60))
        // Projeté à t=30 s, la fin estimée reste la même.
        XCTAssertEqual(snapshot.projected(to: Date(timeIntervalSince1970: 30)).estimatedCompletion(at: Date(timeIntervalSince1970: 30)), Date(timeIntervalSince1970: 60))

        let later = snapshot.projected(to: Date(timeIntervalSince1970: 30))
        XCTAssertEqual(later.items[0].downloaded, 700)
        XCTAssertEqual(later.items[0].progress ?? 0, 0.7, accuracy: 0.0001)
        XCTAssertEqual(later.items[0].remaining, 30)

        let done = snapshot.projected(to: Date(timeIntervalSince1970: 120))
        XCTAssertTrue(done.items[0].isComplete)
        XCTAssertFalse(done.items[0].isActive)
        XCTAssertEqual(done.active.count, 0)
    }

    func testDecodesOldSnapshotFormat() throws {
        let json = #"{"updatedAt":"2026-01-01T00:00:00Z","items":[{"id":"a","title":"t","nasName":"n","status":"x","speed":1,"isActive":true,"isComplete":false}]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(DownloadsSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.items.first?.size, 0)
        XCTAssertEqual(snapshot.nasStatus, [])
    }
}

final class SystemInfoTests: XCTestCase {
    func testDecodesDSMInfo() throws {
        let json = #"{"model":"DS1621+","version_string":"DSM 7.2.2-72806 Update 3","temperature":"41","uptime":123456,"ram":4096}"#
        let info = try JSONDecoder().decode(SystemInfo.self, from: Data(json.utf8))
        XCTAssertEqual(info, SystemInfo(model: "DS1621+", version: "DSM 7.2.2-72806 Update 3", temperature: 41, uptime: 123456))
    }
}

final class DemoTests: XCTestCase {
    func testDemoNASDrivesTheRealClient() async throws {
        let transports = DemoEnvironment.transports()
        let (configuration, _, _) = DemoEnvironment.nasList[0]
        let connection = NASConnection(
            configuration: configuration,
            secrets: DemoEnvironment.secrets(),
            deviceName: "Test",
            transportFactory: { configuration, _ in transports[configuration.id]! },
            otpProvider: { _, _ in XCTFail("pas d'OTP en démo"); return nil }
        )
        let tasks = try await connection.listTasks()
        XCTAssertEqual(tasks.count, 5)
        XCTAssertEqual(tasks.first?.status, .downloading)
        XCTAssertGreaterThan(tasks.first?.downloadSpeed ?? 0, 0)
        let info = try await connection.systemInfo()
        XCTAssertEqual(info.model, "DS1621+")

        try await connection.add(urls: ["https://example.org/test.zip"], destination: "video/Films")
        let afterAdd = try await connection.listTasks()
        XCTAssertEqual(afterAdd.count, 6)
        XCTAssertEqual(afterAdd.first { $0.title == "test.zip" }?.destination, "video/Films")

        try await connection.perform(.pause, ids: [afterAdd[0].id])
        let paused = try await connection.listTasks().first { $0.id == afterAdd[0].id }
        XCTAssertEqual(paused?.status, .paused)

        let folders = try await connection.sharedFolders()
        XCTAssertEqual(folders.map(\.name), ["video", "music", "downloads", "Logiciels"])
        let subfolders = try await connection.subfolders(of: "/video")
        XCTAssertEqual(subfolders.first?.path, "/video/Films")

        let failed = try await NASConnection(
            configuration: DemoEnvironment.nasList[2].0, secrets: DemoEnvironment.secrets(), deviceName: "T",
            transportFactory: { configuration, _ in transports[configuration.id]! }, otpProvider: { _, _ in nil }
        ).listTasks()
        XCTAssertEqual(failed.first { $0.status == .error }?.statusDetail, "broken_link")
    }
}

final class SyncTests: XCTestCase {
    func testDeviceTokenNeverSyncs() {
        let id = UUID()
        XCTAssertTrue(SecretKey.password(nas: id).isSynchronizable)
        XCTAssertTrue(SecretKey.totpSecret(nas: id).isSynchronizable)
        XCTAssertTrue(SecretKey.oneFichierAPIKey.isSynchronizable)
        XCTAssertFalse(SecretKey.deviceToken(nas: id).isSynchronizable)
        XCTAssertFalse(SecretKey.all(for: [id]).contains(.deviceToken(nas: id)))
        XCTAssertEqual(SecretKey.password(nas: id).label, "mot de passe NAS")
    }

    func testICloudSyncDefaultsToOnForOldSettings() throws {
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"nasList":[]}"#.utf8))
        XCTAssertTrue(settings.iCloudSync)
    }
}

final class SettingsSyncTests: XCTestCase {
    func testDecisions() throws {
        let nas = NASConfiguration(name: "Bureau", account: "admin", endpoints: [])
        let empty = AppSettings()
        var configured = AppSettings(nasList: [nas])
        configured.rules = []
        let t0 = Date(timeIntervalSince1970: 1000)
        let t1 = Date(timeIntervalSince1970: 2000)
        let remote = CloudSettingsEnvelope(settings: configured, modifiedAt: t0, device: "Mac")

        // Nouvel iPhone : adopte les réglages du Mac.
        XCTAssertEqual(SettingsSyncDecision.decide(local: empty, localModifiedAt: t1, remote: remote), .applyRemote)
        // Rien dans iCloud : on y envoie les réglages locaux (s'il y en a).
        XCTAssertEqual(SettingsSyncDecision.decide(local: configured, localModifiedAt: t0, remote: nil), .pushLocal)
        XCTAssertEqual(SettingsSyncDecision.decide(local: empty, localModifiedAt: nil, remote: nil), .nothing)
        // Identiques : rien à faire.
        XCTAssertEqual(SettingsSyncDecision.decide(local: configured, localModifiedAt: t1, remote: remote), .nothing)
        // La modification la plus récente l'emporte.
        var newer = configured
        newer.autoExtract.toggle()
        XCTAssertEqual(SettingsSyncDecision.decide(local: newer, localModifiedAt: t1, remote: remote), .pushLocal)
        XCTAssertEqual(SettingsSyncDecision.decide(local: newer, localModifiedAt: Date(timeIntervalSince1970: 500), remote: remote), .applyRemote)

        // Des réglages iCloud vides, même plus récents, n'effacent pas les NAS.
        let blank = CloudSettingsEnvelope(settings: empty, modifiedAt: t1, device: "Mac")
        XCTAssertEqual(SettingsSyncDecision.decide(local: configured, localModifiedAt: nil, remote: blank), .pushLocal)

        let data = try remote.encoded()
        XCTAssertEqual(CloudSettingsEnvelope.decode(data), remote)
        XCTAssertNil(CloudSettingsEnvelope.decode(Data("{}".utf8)))
    }
}

final class OneFichierDirectLinkTests: XCTestCase {
    final class FakeAPI: HTTPTransport, @unchecked Sendable {
        var requests: [[String: Any]] = []
        let lock = NSLock()
        func record(_ body: [String: Any]) { lock.lock(); requests.append(body); lock.unlock() }
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            XCTAssertEqual(request.url.absoluteString, "https://api.1fichier.com/v1/download/get_token.cgi")
            XCTAssertEqual(request.headers["Authorization"], "Bearer KEY")
            let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any] ?? [:]
            record(body)
            let url = body["url"] as? String ?? ""
            if url.contains("dead") {
                return HTTPResponse(statusCode: 200, body: Data(#"{"status":"KO","message":"Resource not found #469"}"#.utf8))
            }
            return HTTPResponse(statusCode: 200, body: Data(#"{"url":"https://a-14.1fichier.com/p123456789","status":"OK"}"#.utf8))
        }
    }

    func testResolvesOnlyOneFichierLinksAndKeepsFailures() async {
        let fake = FakeAPI()
        let api = OneFichierAPI(apiKey: "KEY", transport: fake)
        let links = [
            URL(string: "https://1fichier.com/?abc")!,
            URL(string: "https://example.org/f.zip")!,
            URL(string: "https://1fichier.com/?dead")!,
        ]
        let result = await api.resolveDirectLinks(links, pause: 0)
        XCTAssertEqual(result.links.map(\.absoluteString), [
            "https://a-14.1fichier.com/p123456789",
            "https://example.org/f.zip",
            "https://1fichier.com/?dead",
        ])
        XCTAssertEqual(result.problems.count, 1)
        XCTAssertTrue(result.problems[0].contains("supprimé"))
        XCTAssertEqual(fake.requests.count, 2, "pas d'appel pour un lien non 1fichier")
        XCTAssertEqual(fake.requests.first?["restrict_ip"] as? Int, 0)
    }
}
