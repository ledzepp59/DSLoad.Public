import XCTest
@testable import DSLoadKit

final class NASConnectionTests: XCTestCase {
    private func makeConfiguration(generatesOTP: Bool = false) -> NASConfiguration {
        NASConfiguration(
            name: "Bureau",
            account: "admin",
            endpoints: [
                NASEndpoint(kind: .remote, host: "monnas.synology.me", port: 5001),
                NASEndpoint(kind: .local, host: "192.168.1.10", port: 5001),
            ],
            defaultDestination: "downloads",
            generatesOTP: generatesOTP
        )
    }

    private actor Counter {
        var value = 0
        func increment() { value += 1 }
    }

    func testFirstLoginAsksOTPThenStoresDeviceToken() async throws {
        let nas = MockNAS()
        nas.validDeviceToken = nil
        let configuration = makeConfiguration()
        let secrets = InMemorySecretStore([.password(nas: configuration.id): "secret"])
        let prompts = Counter()

        let connection = NASConnection(
            configuration: configuration, secrets: secrets, deviceName: "Test",
            transportFactory: { _, _ in nas },
            otpProvider: { _, failed in
                await prompts.increment()
                return failed ? "123456" : "999999"
            }
        )
        try await connection.add(urls: ["https://1fichier.com/?abc"])

        let promptCount = await prompts.value
        XCTAssertEqual(promptCount, 2, "un code faux puis un code juste")
        XCTAssertEqual(try secrets.string(for: .deviceToken(nas: configuration.id)), "DID-NEW")
        let endpoint = await connection.activeEndpoint
        XCTAssertEqual(endpoint?.kind, .local, "l'adresse locale est préférée")
        XCTAssertEqual(nas.calls.last?.parameters["destination"], #""downloads""#)
    }

    func testDeviceTokenAvoidsOTP() async throws {
        let nas = MockNAS()
        let configuration = makeConfiguration()
        let secrets = InMemorySecretStore([
            .password(nas: configuration.id): "secret",
            .deviceToken(nas: configuration.id): "DID-OK",
        ])
        let connection = NASConnection(
            configuration: configuration, secrets: secrets, deviceName: "Test",
            transportFactory: { _, _ in nas },
            otpProvider: { _, _ in XCTFail("pas d'OTP attendu"); return nil }
        )
        _ = try await connection.listTasks()
    }

    func testGeneratedOTPFromStoredSeed() async throws {
        let nas = MockNAS()
        nas.validDeviceToken = nil
        let configuration = makeConfiguration(generatesOTP: true)
        let seed = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"
        let date = Date(timeIntervalSince1970: 59)
        nas.expectedOTP = TOTP(base32OrURI: seed)!.code(at: date)
        let secrets = InMemorySecretStore([
            .password(nas: configuration.id): "secret",
            .totpSecret(nas: configuration.id): seed,
        ])
        let connection = NASConnection(
            configuration: configuration, secrets: secrets, deviceName: "Test",
            transportFactory: { _, _ in nas },
            otpProvider: { _, _ in XCTFail("le code doit être généré"); return nil },
            now: { date }
        )
        _ = try await connection.listTasks()
    }

    func testCancelledOTPStopsLogin() async {
        let nas = MockNAS()
        nas.validDeviceToken = nil
        let configuration = makeConfiguration()
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret"]),
            deviceName: "Test",
            transportFactory: { _, _ in nas },
            otpProvider: { _, _ in nil }
        )
        do {
            _ = try await connection.listTasks()
            XCTFail()
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testSessionExpiryReconnectsTransparently() async throws {
        let nas = MockNAS()
        let configuration = makeConfiguration()
        let secrets = InMemorySecretStore([
            .password(nas: configuration.id): "secret",
            .deviceToken(nas: configuration.id): "DID-OK",
        ])
        let connection = NASConnection(
            configuration: configuration, secrets: secrets, deviceName: "Test",
            transportFactory: { _, _ in nas }, otpProvider: { _, _ in nil }
        )
        _ = try await connection.listTasks()
        nas.sessionValid = false
        _ = try await connection.listTasks()
        XCTAssertEqual(nas.calls.filter { $0.method == "login" }.count, 2)
    }

    func testUnreachableNAS() async {
        let nas = MockNAS()
        nas.unreachable = true
        let configuration = makeConfiguration()
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret"]),
            deviceName: "Test", transportFactory: { _, _ in nas }, otpProvider: { _, _ in nil }
        )
        do {
            _ = try await connection.listTasks()
            XCTFail()
        } catch {
            XCTAssertEqual(error as? SynologyError, .endpointsFailed([
                "https://monnas.synology.me:5001 — hors ligne",
                "https://192.168.1.10:5001 — hors ligne",
            ].sorted { $0.contains("192") && !$1.contains("192") }))
        }
    }

    func testUntrustedCertificateIsSurfaced() async {
        struct BadCert: HTTPTransport {
            func send(_ request: HTTPRequest) async throws -> HTTPResponse {
                throw TransportError.untrustedCertificate(host: "192.168.1.10", sha256: "abcd")
            }
        }
        let configuration = makeConfiguration()
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret"]),
            deviceName: "Test", transportFactory: { _, _ in BadCert() }, otpProvider: { _, _ in nil }
        )
        do {
            _ = try await connection.listTasks()
            XCTFail()
        } catch {
            XCTAssertEqual(error as? TransportError, .untrustedCertificate(host: "192.168.1.10", sha256: "abcd"))
        }
    }
}

final class NoDuplicateTests: XCTestCase {
    func testTimedOutCreateIsNotReplayed() async throws {
        let nas = MockNAS()
        nas.createTimeouts = 1
        let configuration = NASConfiguration(name: "NAS", account: "a", endpoints: [NASEndpoint(kind: .local, host: "nas")])
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OK"]),
            deviceName: "Test", transportFactory: { _, _ in nas }, otpProvider: { _, _ in nil }
        )
        do {
            try await connection.add(urls: ["https://a.com/f.zip"])
            XCTFail("le délai dépassé doit remonter")
        } catch {
            XCTAssertEqual(error as? TransportError, .timedOut)
        }
        XCTAssertEqual(nas.calls.filter { $0.method == "create" }.count, 1, "pas de doublon")

        // La liste, elle, est rejouée sans risque.
        _ = try await connection.listTasks()
    }
}

final class DiagnosticsTests: XCTestCase {
    func testDiagnosticReportsEachStep() async {
        let nas = MockNAS()
        let configuration = NASConfiguration(name: "Bureau", account: "admin", endpoints: [
            NASEndpoint(kind: .local, host: "192.168.1.10"),
            NASEndpoint(kind: .remote, host: "monnas.synology.me"),
        ])
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OK"]),
            deviceName: "Test",
            transportFactory: { _, endpoint in
                endpoint.kind == .local ? nas as any HTTPTransport : FailingTransport()
            },
            otpProvider: { _, _ in XCTFail("pas d'OTP"); return nil }
        )
        let steps = await connection.diagnose()
        XCTAssertEqual(steps.map(\.title), ["Adresse locale", "Download Station", "File Station", "Accès distant", "Compte", "Tâches"])
        XCTAssertEqual(steps.map(\.outcome), [.success, .success, .warning, .failure, .success, .success])
    }

    func testDiagnosticWithoutPassword() async {
        let configuration = NASConfiguration(name: "NAS", account: "a", endpoints: [NASEndpoint(kind: .local, host: "nas")])
        let connection = NASConnection(
            configuration: configuration, secrets: InMemorySecretStore(), deviceName: "T",
            transportFactory: { _, _ in MockNAS() }, otpProvider: { _, _ in nil }
        )
        let steps = await connection.diagnose()
        XCTAssertEqual(steps.last?.title, "Compte")
        XCTAssertEqual(steps.last?.outcome, .failure)
    }
}

struct FailingTransport: HTTPTransport {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw TransportError.timedOut }
}

final class QuickConnectTests: XCTestCase {
    static let response = #"""
    [{"command":"get_server_info","env":{"control_host":"cnc.quickconnect.to","relay_region":"fr2"},"errno":0,"id":"dsm_portal_https",
      "server":{"ddns":"monnas.synology.me","external":{"ip":"81.1.2.3","ipv6":"::"},"fqdn":"NULL","gateway":"192.168.1.1",
                "interface":[{"ip":"192.168.1.10","mask":"255.255.255.0","name":"eth0"}],"serverID":"123"},
      "service":{"port":5001,"ext_port":15001,"pingpong":"CONNECTED","relay_ip":"1.2.3.4","relay_port":443},
      "smartdns":{"host":"monnas.direct.quickconnect.to","lan":["192-168-1-10.monnas.direct.quickconnect.to"],"external":"81-1-2-3.monnas.direct.quickconnect.to"},
      "version":1},
     {"command":"get_server_info","errno":4,"id":"dsm_portal","version":1}]
    """#

    struct Fake: HTTPTransport {
        let body: String
        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            XCTAssertEqual(request.url, QuickConnect.serviceURL)
            let sent = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [[String: Any]]
            XCTAssertEqual(sent?.first?["serverID"] as? String, "monnas")
            return HTTPResponse(statusCode: 200, body: Data(body.utf8))
        }
    }

    func testResolvesCandidatesInOrder() async throws {
        let endpoints = try await QuickConnect.resolve(id: "monnas", transport: Fake(body: Self.response))
        XCTAssertEqual(endpoints.map(\.displayString), [
            "https://192-168-1-10.monnas.direct.quickconnect.to:5001",
            "https://192.168.1.10:5001",
            "https://monnas.direct.quickconnect.to:15001",
            "https://monnas.synology.me:15001",
            "https://81.1.2.3:15001",
            "https://monnas.fr2.quickconnect.to:443",
        ])
        XCTAssertEqual(endpoints.map(\.kind), [.local, .local, .remote, .remote, .remote, .remote])
    }

    /// Relais autorisé mais pas encore ouvert (pas de « relay_ip ») : l'adresse relais est
    /// quand même proposée, et l'ouverture du relais est demandée à Synology.
    func testRelayRequestedWhenNotYetOpen() async throws {
        final class Recorder: HTTPTransport, @unchecked Sendable {
            let lock = NSLock()
            var commands: [String] = []
            func record(_ command: String) { lock.lock(); commands.append(command); lock.unlock() }
            func send(_ request: HTTPRequest) async throws -> HTTPResponse {
                let sent = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [[String: Any]]
                record(sent?.first?["command"] as? String ?? "?")
                let body = QuickConnectTests.response.replacingOccurrences(of: #","relay_ip":"1.2.3.4","relay_port":443"#, with: "")
                return HTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
        }
        let recorder = Recorder()
        let endpoints = try await QuickConnect.resolve(id: "monnas2", transport: recorder)
        XCTAssertEqual(endpoints.last?.displayString, "https://monnas2.fr2.quickconnect.to:443")
        XCTAssertEqual(recorder.commands, ["get_server_info", "request_tunnel"])
    }

    func testConnectionMergesQuickConnectEndpoints() async throws {
        let nas = MockNAS()
        let configuration = NASConfiguration(
            name: "Bureau", account: "admin",
            endpoints: [NASEndpoint(kind: .local, host: "192.168.1.10", port: 5001)],
            quickConnectID: "monnas"
        )
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OK"]),
            deviceName: "T",
            transportFactory: { _, endpoint in
                endpoint.host == "global.quickconnect.to" ? Fake(body: Self.response) as any HTTPTransport : nas
            },
            otpProvider: { _, _ in nil }
        )
        let candidates = await connection.candidateEndpoints()
        XCTAssertEqual(candidates.count, 6, "l'adresse locale saisie n'est pas dupliquée")
        XCTAssertEqual(candidates.first?.host, "192.168.1.10")
        _ = try await connection.listTasks()
    }

    func testOldConfigurationWithoutQuickConnectDecodes() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","name":"NAS","account":"a","endpoints":[],"defaultDestination":"","trustedCertificateSHA256":[],"generatesOTP":false}"#
        let configuration = try JSONDecoder().decode(NASConfiguration.self, from: Data(json.utf8))
        XCTAssertNil(configuration.quickConnectID)
    }
}

final class RobustnessTests: XCTestCase {
    private actor Counter {
        var value = 0
        func increment() { value += 1 }
    }

    func testConcurrentCallsShareOneLoginAndOnePrompt() async throws {
        let nas = MockNAS()
        nas.validDeviceToken = nil
        let configuration = NASConfiguration(name: "NAS", account: "a", endpoints: [NASEndpoint(kind: .local, host: "nas")])
        let prompts = Counter()
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret"]),
            deviceName: "T", transportFactory: { _, _ in nas },
            otpProvider: { _, _ in
                await prompts.increment()
                try? await Task.sleep(nanoseconds: 50_000_000)
                return "123456"
            }
        )
        async let a = connection.listTasks()
        async let b = connection.listTasks()
        async let c = connection.add(urls: ["https://a.com/f.zip"])
        _ = try await (a, b, c)
        let count = await prompts.value
        XCTAssertEqual(count, 1, "un seul code demandé")
        XCTAssertEqual(nas.calls.filter { $0.method == "login" }.count, 2, "403 puis connexion avec le code")
    }

    func testBackgroundRefreshNeverPrompts() async {
        let nas = MockNAS()
        nas.validDeviceToken = nil
        let configuration = NASConfiguration(name: "NAS", account: "a", endpoints: [NASEndpoint(kind: .local, host: "nas")])
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret"]),
            deviceName: "T", transportFactory: { _, _ in nas },
            otpProvider: { _, _ in XCTFail("pas de demande en arrière-plan"); return nil }
        )
        do {
            _ = try await connection.listTasks(interactive: false)
            XCTFail()
        } catch {
            XCTAssertEqual(error as? SynologyError, .otpRequired)
        }
    }

    func testLastTypedCodeIsAlwaysTried() async throws {
        let nas = MockNAS()
        nas.validDeviceToken = nil
        nas.expectedOTP = "333333"
        let configuration = NASConfiguration(name: "NAS", account: "a", endpoints: [NASEndpoint(kind: .local, host: "nas")])
        let codes = ["111111", "222222", "333333"]
        let index = Counter()
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret"]),
            deviceName: "T", transportFactory: { _, _ in nas },
            otpProvider: { _, _ in
                let i = await index.value
                await index.increment()
                return codes[i]
            }
        )
        _ = try await connection.listTasks()
        XCTAssertEqual(nas.calls.filter { $0.method == "login" }.compactMap { $0.parameters["otp_code"] }, codes)
    }

    func testPreferredEndpointDoesNotWaitForSlowOnes() async throws {
        struct Slow: HTTPTransport {
            func send(_ request: HTTPRequest) async throws -> HTTPResponse {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                throw TransportError.timedOut
            }
        }
        let nas = MockNAS()
        let configuration = NASConfiguration(name: "NAS", account: "a", endpoints: [
            NASEndpoint(kind: .local, host: "fast"), NASEndpoint(kind: .remote, host: "slow"),
        ])
        let connection = NASConnection(
            configuration: configuration,
            secrets: InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OK"]),
            deviceName: "T",
            transportFactory: { _, endpoint in endpoint.host == "fast" ? nas as any HTTPTransport : Slow() },
            otpProvider: { _, _ in nil }
        )
        let start = Date()
        _ = try await connection.listTasks()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testMultipartArchives() {
        XCTAssertEqual(ExtractionService.multipartBaseName("Film.part2.rar"), "film")
        XCTAssertEqual(ExtractionService.multipartBaseName("Film.r01"), "film")
        XCTAssertEqual(ExtractionService.multipartBaseName("Film.7z.003"), "film")
        XCTAssertNil(ExtractionService.multipartBaseName("Film.zip"))
        let part1 = DownloadTask(id: "1", title: "Film.part1.rar", status: .finished, destination: "dl")
        let part2 = DownloadTask(id: "2", title: "Film.part2.rar", status: .downloading, destination: "dl")
        let other = DownloadTask(id: "3", title: "Autre.part1.rar", status: .downloading, destination: "dl")
        XCTAssertFalse(ExtractionService.allPartsFinished(of: part1, among: [part1, part2, other]))
        var done = part2
        done.status = .finished
        XCTAssertTrue(ExtractionService.allPartsFinished(of: part1, among: [part1, done, other]))
    }

    func testSeedingTorrentIsNotRelocated() {
        let nas = NASConfiguration(name: "NAS", account: "a", endpoints: [])
        var settings = AppSettings(nasList: [nas], rules: [RoutingRule(name: "Films", conditions: [.fileExtension(["mkv"])], destination: "video")])
        settings.rulesEnabled = true
        let seeding = DownloadTask(id: "1", title: "Film.mkv", status: .seeding, destination: "dl", uri: "magnet:?xt=x")
        XCTAssertNil(LinkDispatcher.relocation(for: seeding, on: nas, settings: settings))
    }

    func testTaskFinishedBetweenPollsIsReported() {
        var detector = TaskChangeDetector()
        _ = detector.update(with: [])
        let quick = DownloadTask(id: "9", title: "petit.zip", status: .finished)
        XCTAssertEqual(detector.update(with: [quick]), [.added(quick), .completed(quick)])
    }
}

final class NetworkDiagnosisTests: XCTestCase {
    func testExplainsEachCause() {
        let local = URL(string: "https://192.168.1.10:5001")!
        XCTAssertTrue(NetworkDiagnosis.explain(URLError(.cannotConnectToHost), url: local).contains("HTTPS n'est peut-être pas activé"))
        XCTAssertTrue(NetworkDiagnosis.explain(URLError(.notConnectedToInternet), url: local).contains("Réseau local"))
        XCTAssertEqual(NetworkDiagnosis.explain(URLError(.notConnectedToInternet), url: URL(string: "https://monnas.synology.me")!), "pas de connexion Internet")
        XCTAssertTrue(NetworkDiagnosis.explain(URLError(.cannotFindHost), url: URL(string: "https://nas.exemple")!).contains("« nas.exemple » introuvable"))

        let endpoint = NASEndpoint(kind: .local, host: "192.168.1.10")
        XCTAssertTrue(NetworkDiagnosis.explain(TransportError.timedOut, endpoint: endpoint).contains("NAS éteint"))
        XCTAssertTrue(NetworkDiagnosis.explain(TransportError.httpStatus(404), endpoint: endpoint).contains("pas de DSM"))
        XCTAssertTrue(NetworkDiagnosis.explain(SynologyError.invalidResponse, endpoint: endpoint).contains("ce n'est pas DSM"))

        XCTAssertTrue(NetworkDiagnosis.isLocal("192.168.1.10"))
        XCTAssertTrue(NetworkDiagnosis.isLocal("172.20.0.1"))
        XCTAssertTrue(NetworkDiagnosis.isLocal("nas.local"))
        XCTAssertFalse(NetworkDiagnosis.isLocal("81.1.2.3"))
        XCTAssertFalse(NetworkDiagnosis.isLocal("monnas.synology.me"))
    }

    func testUnreachableMessageListsEveryAddress() {
        let error = SynologyError.endpointsFailed(["https://192.168.1.10:5001 — connexion refusée", "https://monnas.synology.me:5001 — pas de réponse"])
        XCTAssertEqual(error.errorDescription, "Injoignable :\n• https://192.168.1.10:5001 — connexion refusée\n• https://monnas.synology.me:5001 — pas de réponse")
    }
}

final class RememberedDeviceTests: XCTestCase {
    /// Après un premier code OTP, les connexions suivantes (nouvelle session, relance de l'app)
    /// se font avec le jeton d'appareil, sans jamais redemander de code.
    func testOTPAskedOnlyOnceAcrossSessions() async throws {
        let nas = MockNAS()
        nas.validDeviceToken = "DID-NEW"
        let configuration = NASConfiguration(name: "NAS3", account: "admin", endpoints: [NASEndpoint(kind: .local, host: "nas3")])
        let secrets = InMemorySecretStore([.password(nas: configuration.id): "secret"])
        actor Prompts { var count = 0; func add() { count += 1 } }
        let prompts = Prompts()
        func makeConnection() -> NASConnection {
            NASConnection(configuration: configuration, secrets: secrets, deviceName: "DSLoad (Mac)",
                          transportFactory: { _, _ in nas },
                          otpProvider: { _, _ in await prompts.add(); return "123456" })
        }

        // 1re connexion : code demandé, jeton enregistré.
        _ = try await makeConnection().listTasks()
        XCTAssertEqual(try secrets.string(for: .deviceToken(nas: configuration.id)), "DID-NEW")

        // Relance de l'app, puis session expirée : aucune nouvelle demande.
        let second = makeConnection()
        _ = try await second.listTasks()
        nas.sessionValid = false
        _ = try await second.listTasks()

        let count = await prompts.count
        XCTAssertEqual(count, 1)
        // La relance reprend la session mémorisée (aucune connexion) ; l'expiration en impose une, avec le jeton.
        let tokenLogins = nas.calls.filter { $0.method == "login" && $0.parameters["device_id"] == "DID-NEW" }
        XCTAssertEqual(tokenLogins.count, 1)
        XCTAssertTrue(tokenLogins.allSatisfy { $0.parameters["enable_device_token"] == nil && $0.parameters["otp_code"] == nil })
    }

    /// Un relevé en arrière-plan refusé par DSM ne doit pas effacer le jeton (sinon l'app
    /// redemande le code au lancement suivant).
    func testBackgroundRefusalKeepsDeviceToken() async throws {
        let nas = MockNAS()
        nas.validDeviceToken = "DID-OTHER"
        let configuration = NASConfiguration(name: "NAS3", account: "admin", endpoints: [NASEndpoint(kind: .local, host: "nas3")])
        let secrets = InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OLD"])
        let connection = NASConnection(configuration: configuration, secrets: secrets, deviceName: "DSLoad (iPhone)",
                                       transportFactory: { _, _ in nas }, otpProvider: { _, _ in nil })
        do {
            _ = try await connection.listTasks(interactive: false)
            XCTFail("un code aurait dû être exigé")
        } catch SynologyError.otpRequired {}
        XCTAssertEqual(try secrets.string(for: .deviceToken(nas: configuration.id)), "DID-OLD")
    }

    /// DSM 7.2+ renvoie le jeton sous « device_id » (et non « did ») : il doit être enregistré.
    func testDeviceTokenReturnedAsDeviceID() async throws {
        let nas = MockNAS()
        nas.validDeviceToken = "DID-7"
        nas.deviceTokenKey = "device_id"
        let configuration = NASConfiguration(name: "NAS3", account: "admin", endpoints: [NASEndpoint(kind: .local, host: "nas3")])
        let secrets = InMemorySecretStore([.password(nas: configuration.id): "secret"])
        let connection = NASConnection(configuration: configuration, secrets: secrets, deviceName: "DSLoad (iPhone)",
                                       transportFactory: { _, _ in nas }, otpProvider: { _, _ in "123456" })
        _ = try await connection.listTasks()
        XCTAssertEqual(try secrets.string(for: .deviceToken(nas: configuration.id)), "DID-7")
    }

    /// Une adresse distante qui mène à un autre NAS (même box) est écartée : le jeton du bon
    /// NAS est conservé et celui de l'autre n'est pas enregistré.
    func testForeignNASIsRejectedWithoutLosingToken() async throws {
        let nas = MockNAS()
        nas.serial = "OTHER-NAS"
        nas.validDeviceToken = "DID-OF-OTHER"
        let configuration = NASConfiguration(name: "NAS3", account: "admin", endpoints: [NASEndpoint(kind: .remote, host: "monnas3.synology.me")])
        let secrets = InMemorySecretStore([
            .password(nas: configuration.id): "secret",
            .deviceToken(nas: configuration.id): "DID-NAS3",
            .serial(nas: configuration.id): "NAS3-SERIAL",
        ])
        let connection = NASConnection(configuration: configuration, secrets: secrets, deviceName: "DSLoad (iPhone)",
                                       transportFactory: { _, _ in nas }, otpProvider: { _, _ in "123456" })
        do {
            _ = try await connection.listTasks()
            XCTFail("l'autre NAS aurait dû être écarté")
        } catch let SynologyError.wrongNAS(host, model) {
            XCTAssertEqual(host, "monnas3.synology.me")
            XCTAssertEqual(model, "DS418")
        }
        XCTAssertEqual(try secrets.string(for: .deviceToken(nas: configuration.id)), "DID-NAS3")
        // Ensuite, l'adresse est écartée d'office : plus aucune demande de code.
        let logins = nas.calls.filter { $0.method == "login" }.count
        _ = try? await connection.listTasks()
        XCTAssertEqual(nas.calls.filter { $0.method == "login" }.count, logins)
    }

    /// Première connexion par le réseau local : le numéro de série est mémorisé.
    func testSerialRememberedOnLocalConnection() async throws {
        let nas = MockNAS()
        nas.serial = "NAS3-SERIAL"
        let configuration = NASConfiguration(name: "NAS3", account: "admin", endpoints: [NASEndpoint(kind: .local, host: "192.168.1.12")])
        let secrets = InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OK"])
        let connection = NASConnection(configuration: configuration, secrets: secrets, deviceName: "DSLoad (Mac)",
                                       transportFactory: { _, _ in nas }, otpProvider: { _, _ in nil })
        _ = try await connection.listTasks()
        XCTAssertEqual(try secrets.string(for: .serial(nas: configuration.id)), "NAS3-SERIAL")
    }

    /// Un envoi depuis Safari / Partager / widget reprend la session ouverte : ni découverte
    /// ni connexion, une seule requête au NAS.
    func testStoredSessionIsReusedWithoutLogin() async throws {
        let nas = MockNAS()
        let configuration = NASConfiguration(name: "NAS3", account: "admin", endpoints: [NASEndpoint(kind: .remote, host: "nas3")])
        let secrets = InMemorySecretStore([.password(nas: configuration.id): "secret", .deviceToken(nas: configuration.id): "DID-OK"])
        func make() -> NASConnection {
            NASConnection(configuration: configuration, secrets: secrets, deviceName: "DSLoad (Mac)",
                          transportFactory: { _, _ in nas }, otpProvider: { _, _ in nil })
        }
        let first = make()
        _ = try await first.listTasks(interactive: false)
        await first.release()
        let before = nas.calls.count

        try await make().add(urls: ["https://example.org/a.zip"], destination: "", interactive: false)
        let calls = Array(nas.calls.dropFirst(before))
        XCTAssertEqual(calls.map(\.method), ["create"])

        // Session expirée côté NAS : reconnexion transparente, puis la requête passe.
        nas.sessionValid = false
        _ = try await make().listTasks(interactive: false)
        XCTAssertEqual(nas.calls.last?.method, "list")
    }
}
