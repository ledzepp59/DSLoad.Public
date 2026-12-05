import XCTest
@testable import DSLoadKit

/// Anti-doublon, espace libre et registre de consommation.
final class LibraryTests: XCTestCase {
    // MARK: Noms de release

    func testReleaseNameParsing() {
        let film = ReleaseName("Backrooms.2026.MULTI.VF2.2160p.UHD.BluRay.REMUX.TrueHD.Atmos.7.1.HEVC-HYPERION.mkv")
        XCTAssertEqual(film?.title, "backrooms")
        XCTAssertEqual(film?.year, 2026)
        XCTAssertEqual(film?.key, "backrooms 2026")

        let long = ReleaseName("La.Bataille.de.Gaulle.J.Ecris.Ton.Nom.2025.MULTi.2160p.HDR.DV.WEB.H265-SUPPLY.mkv")
        XCTAssertEqual(long?.key, "la bataille de gaulle j ecris ton nom 2025")

        let episode = ReleaseName("The.Office.US.S03E07.1080p.WEB.x264.mkv")
        XCTAssertEqual(episode?.key, "the office us s03e07")
        XCTAssertEqual(ReleaseName("Show 1x05 FRENCH.avi")?.key, "show s01e05")
        XCTAssertEqual(ReleaseName("Série.S02.COMPLETE.FRENCH.1080p.zip")?.key, "serie s02")

        // Titre commençant par une année : ce n'est pas l'année de sortie.
        XCTAssertEqual(ReleaseName("1917.2019.MULTi.2160p.mkv")?.key, "1917 2019")
        XCTAssertEqual(ReleaseName("Album.zip.html")?.title, "album")
        XCTAssertNil(ReleaseName("x.mkv"))
        XCTAssertNil(ReleaseName("2160p.mkv"))
    }

    func testDuplicateMatching() {
        let candidates: [(nasName: String, name: String, location: DuplicateMatch.Location, size: Int64?)] = [
            ("NAS3", "Backrooms.2026.MULTI.1080p.WEB.H264-TEAM.mkv", .file(path: "/nas3/Films/Backrooms.2026.MULTI.1080p.WEB.H264-TEAM.mkv"), 4_000_000_000),
            ("Bureau", "Backrooms.2026.MULTI.VF2.2160p.HEVC-HYPERION.mkv", .task(status: .downloading), nil),
            ("Bureau", "Other.Film.2026.mkv", .task(status: .finished), nil),
        ]
        let matches = DuplicateFinder.matches(for: "Backrooms.2026.MULTI.VF2.2160p.HEVC-HYPERION.mkv", among: candidates)
        XCTAssertEqual(matches.count, 2)
        XCTAssertEqual(matches.first?.kind, .identical)
        XCTAssertTrue(matches[0].isBlocking)
        XCTAssertEqual(matches[1].kind, .otherVersion)
        XCTAssertFalse(matches[1].isBlocking)
        XCTAssertTrue(matches[1].summary.contains("/nas3/Films"))

        // Une autre version encore en cours de téléchargement bloque aussi.
        let running = DuplicateFinder.matches(for: "Backrooms.2026.1080p.mkv", among: [candidates[1]])
        XCTAssertEqual(running.first?.kind, .otherVersion)
        XCTAssertTrue(running.first?.isBlocking ?? false)

        XCTAssertEqual(DuplicateFinder.searchPattern(for: "The.Strangers.Chapter.3.2026.MULTi.mkv"), "strangers")
    }

    // MARK: En-têtes HTTP

    func testLinkProbeHeaders() {
        let url = URL(string: "https://cdn.example.com/dl/abc?token=1")!
        let quoted = LinkProbe.parse(headers: ["content-type": "video/x-matroska", "content-length": "17000000000",
                                               "content-disposition": #"attachment; filename="Film 2024.mkv""#], url: url)
        XCTAssertEqual(quoted, LinkProbe.Result(fileName: "Film 2024.mkv", size: 17_000_000_000))
        let encoded = LinkProbe.parse(headers: ["content-disposition": "attachment; filename*=UTF-8''%C3%89t%C3%A9.2024.mkv"], url: url)
        XCTAssertEqual(encoded.fileName, "Été.2024.mkv")
        XCTAssertEqual(LinkProbe.parse(headers: ["content-type": "text/html; charset=utf-8", "content-length": "5000"], url: url),
                       LinkProbe.Result(fileName: nil, size: nil))
        XCTAssertEqual(LinkProbe.fallback(URL(string: "https://x.org/files/Album.flac.zip")!)?.fileName, "Album.flac.zip")
        XCTAssertEqual(HTTPResponse(statusCode: 200, body: Data(), headers: ["Content-Length": "3"]).headers["content-length"], "3")
    }

    // MARK: File Station

    func testShareSpacesAndSearchDecoding() throws {
        let shares = Data(#"{"shares":[{"name":"nas3","path":"/nas3","additional":{"volume_status":{"freespace":1200000000000,"totalspace":"16000000000000","readonly":false}}},{"name":"web","path":"/web"}]}"#.utf8)
        let spaces = try FileStationService.decodeShareSpaces(shares)
        XCTAssertEqual(spaces, [.init(name: "nas3", path: "/nas3", free: 1_200_000_000_000, total: 16_000_000_000_000)])

        let search = Data(#"{"finished":false,"files":[{"name":"Films","path":"/nas3/Films","isdir":true},{"name":"Backrooms.2026.mkv","path":"/nas3/Films/Backrooms.2026.mkv","isdir":false,"additional":{"size":42}}]}"#.utf8)
        let page = try FileStationService.decodeSearch(search)
        XCTAssertFalse(page.finished)
        XCTAssertEqual(page.files, [.init(name: "Backrooms.2026.mkv", path: "/nas3/Films/Backrooms.2026.mkv", size: 42)])
    }

    // MARK: Consommation

    func testUsageLedger() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let day1 = calendar.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 12))!
        let day2 = calendar.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 9))!
        var ledger = UsageLedger()

        let old = DownloadTask(id: "a", title: "Old.mkv", status: .finished, size: 10_000, downloaded: 10_000,
                               uri: "https://1fichier.com/?old", createdAt: day1)
        var running = DownloadTask(id: "b", title: "New.mkv", status: .downloading, size: 50_000, downloaded: 1_000,
                                   uri: "https://a-12.1fichier.com/c123/New.mkv", createdAt: day2)
        let torrent = DownloadTask(id: "c", title: "Linux.iso", status: .seeding, size: 3_000, downloaded: 3_000, uri: "magnet:?xt=abc")

        XCTAssertTrue(ledger.record(tasks: [old, running, torrent], nas: "NAS3", now: day2, calendar: calendar))
        // Première vue : chaque tâche compte au jour de sa création.
        XCTAssertEqual(ledger.days["2026-10-27"]?["NAS3|1fichier"], 10_000)
        XCTAssertEqual(ledger.days["2026-10-29"]?["NAS3|1fichier"], 1_000)
        XCTAssertEqual(ledger.days["2026-10-29"]?["NAS3|Torrent"], 3_000)

        // Ensuite, seule la progression compte.
        running.downloaded = 21_000
        ledger.record(tasks: [old, running, torrent], nas: "NAS3", now: day2, calendar: calendar)
        XCTAssertEqual(ledger.days["2026-10-29"]?["NAS3|1fichier"], 21_000)
        XCTAssertFalse(ledger.record(tasks: [old, running, torrent], nas: "NAS3", now: day2, calendar: calendar))

        // Tâche relancée depuis zéro : la nouvelle progression s'ajoute.
        running.downloaded = 500
        ledger.record(tasks: [old, running, torrent], nas: "NAS3", now: day2, calendar: calendar)
        XCTAssertEqual(ledger.days["2026-10-29"]?["NAS3|1fichier"], 21_500)

        // Un autre NAS ne touche pas aux tâches du premier ; une tâche supprimée reste comptée.
        ledger.record(tasks: [], nas: "Bureau", now: day2, calendar: calendar)
        XCTAssertEqual(ledger.lastSeen.count, 3)
        ledger.record(tasks: [running], nas: "NAS3", now: day2, calendar: calendar)
        XCTAssertEqual(ledger.lastSeen.count, 1)

        XCTAssertEqual(ledger.total, 10_000 + 21_500 + 3_000)
        XCTAssertEqual(ledger.total(since: day2, calendar: calendar), 21_500 + 3_000)
        XCTAssertEqual(ledger.entries(calendar: calendar).count, 3)
        XCTAssertEqual(UsageLedger.source(for: DownloadTask(id: "d", title: "x", status: .finished, uri: "https://www.example.org/f.zip")), "example.org")
    }

    func testUsageLedgerPersistence() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var ledger = UsageLedger()
        ledger.record(tasks: [DownloadTask(id: "a", title: "A", status: .downloading, size: 9, downloaded: 4)], nas: "NAS3")
        try ledger.write(to: folder)
        XCTAssertEqual(UsageLedger.read(from: folder), ledger)
        XCTAssertEqual(UsageLedger.read(from: folder.appendingPathComponent("absent")), UsageLedger())
    }
}

/// Mode nuit et notification des liens copiés.
final class QuietHoursTests: XCTestCase {
    func testOvernightWindow() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        func at(_ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 10, day: 30, hour: hour, minute: minute))!
        }
        let night = QuietHours(enabled: true, start: 23 * 60, end: 7 * 60)
        XCTAssertTrue(night.isActive(at: at(23), calendar: calendar))
        XCTAssertTrue(night.isActive(at: at(2, 30), calendar: calendar))
        XCTAssertFalse(night.isActive(at: at(7), calendar: calendar))
        XCTAssertFalse(night.isActive(at: at(15), calendar: calendar))
        let day = QuietHours(enabled: true, start: 9 * 60, end: 18 * 60)
        XCTAssertTrue(day.isActive(at: at(12), calendar: calendar))
        XCTAssertFalse(day.isActive(at: at(20), calendar: calendar))
        XCTAssertFalse(QuietHours(enabled: false).isActive(at: at(23, 30), calendar: calendar))
        XCTAssertEqual(night.endLabel, "07:00")
    }

    func testAutoPauseOnlyResumesWhatItPaused() {
        let running = DownloadTask(id: "a", title: "A", status: .downloading)
        let manual = DownloadTask(id: "b", title: "B", status: .paused)
        let done = DownloadTask(id: "c", title: "C", status: .finished)

        let night = AutoPause.plan(tasks: [running, manual, done], paused: [], shouldPause: true)
        XCTAssertEqual(night.pause, ["a"])
        XCTAssertEqual(night.paused, ["a"])

        // Au matin : seule la tâche suspendue par DSLoad repart.
        var pausedA = running
        pausedA.status = .paused
        let morning = AutoPause.plan(tasks: [pausedA, manual, done], paused: night.paused, shouldPause: false)
        XCTAssertEqual(morning.resume, ["a"])
        XCTAssertEqual(morning.paused, [])
    }

    func testSettingsDecodeWithoutNewKeys() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"nasList":[]}"#.utf8))
        XCTAssertEqual(decoded.quietHours, QuietHours())
        XCTAssertTrue(decoded.notifyCopiedLinks)
    }

    func testLikelyDownload() {
        XCTAssertTrue(LinkExtractor.isLikelyDownload(URL(string: "https://1fichier.com/?abc")!))
        XCTAssertTrue(LinkExtractor.isLikelyDownload(URL(string: "https://cdn.example.org/Film.2024.mkv")!))
        XCTAssertTrue(LinkExtractor.isLikelyDownload(URL(string: "https://x.org/a.part1.rar")!))
        XCTAssertTrue(LinkExtractor.isLikelyDownload(URL(string: "https://x.org/a.r01")!))
        XCTAssertTrue(LinkExtractor.isLikelyDownload(URL(string: "magnet:?xt=urn:btih:abc")!))
        XCTAssertFalse(LinkExtractor.isLikelyDownload(URL(string: "https://www.apple.com/fr/")!))
        XCTAssertFalse(LinkExtractor.isLikelyDownload(URL(string: "https://news.example.org/article.html")!))
    }
}
