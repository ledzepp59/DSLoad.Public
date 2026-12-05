import XCTest
@testable import DSLoadKit

final class SynologyTests: XCTestCase {
    private let baseURL = URL(string: "https://192.168.1.10:5001")!

    private func loggedInService(_ nas: MockNAS) async throws -> DownloadStationService {
        let client = SynologyClient(baseURL: baseURL, transport: nas)
        _ = try await client.login(account: "admin", password: "secret", deviceToken: "DID-OK", deviceName: "Test")
        return DownloadStationService(client: client)
    }

    func testLoginIsPostedAndAsksForDeviceToken() async throws {
        let nas = MockNAS()
        let client = SynologyClient(baseURL: baseURL, transport: nas)
        let result = try await client.login(account: "admin", password: "secret", deviceToken: "DID-OK", deviceName: "Mac")
        XCTAssertEqual(result, LoginResult(sid: "SID-1", deviceToken: "DID-OK"))

        let login = try XCTUnwrap(nas.calls.first { $0.method == "login" })
        XCTAssertEqual(login.request.method, .post)
        XCTAssertEqual(login.request.url.absoluteString, "https://192.168.1.10:5001/webapi/entry.cgi")
        XCTAssertFalse(login.request.url.absoluteString.contains("secret"))
        XCTAssertEqual(login.parameters["version"], "7")
        // Connexion avec le jeton : pas de nouvelle demande d'enregistrement.
        XCTAssertNil(login.parameters["enable_device_token"])
        XCTAssertEqual(login.parameters["device_id"], "DID-OK")
        XCTAssertEqual(login.parameters["device_name"], "Mac")
    }

    func testOTPErrorsAreMapped() async {
        let nas = MockNAS()
        nas.validDeviceToken = nil
        let client = SynologyClient(baseURL: baseURL, transport: nas)
        do {
            _ = try await client.login(account: "a", password: "secret", deviceName: "x")
            XCTFail("OTP attendu")
        } catch { XCTAssertEqual(error as? SynologyError, .otpRequired) }
        do {
            _ = try await client.login(account: "a", password: "secret", otpCode: "000000", deviceName: "x")
            XCTFail("OTP invalide attendu")
        } catch { XCTAssertEqual(error as? SynologyError, .otpInvalid) }
        do {
            _ = try await client.login(account: "a", password: "faux", deviceName: "x")
            XCTFail()
        } catch { XCTAssertEqual(error as? SynologyError, .invalidCredentials) }
    }

    func testCreateUsesDownloadStation2WithJSONParameters() async throws {
        let nas = MockNAS()
        let service = try await loggedInService(nas)
        try await service.createTasks(urls: ["https://1fichier.com/?abc"], destination: "/Téléchargements/Films/")

        let create = try XCTUnwrap(nas.calls.last)
        XCTAssertEqual(create.api, "SYNO.DownloadStation2.Task")
        XCTAssertEqual(create.parameters["version"], "2")
        XCTAssertEqual(create.parameters["type"], #""url""#)
        XCTAssertEqual(create.parameters["url"], #"["https://1fichier.com/?abc"]"#)
        XCTAssertEqual(create.parameters["destination"], #""Téléchargements/Films""#)
        XCTAssertEqual(create.parameters["create_list"], "false")
    }

    func testCreateFallsBackToLegacyAPI() async throws {
        let nas = MockNAS()
        nas.ds2CreateErrorCode = 120
        let service = try await loggedInService(nas)
        try await service.createTasks(urls: ["https://a.com/1", "https://a.com/2"], destination: "")

        let create = try XCTUnwrap(nas.calls.last)
        XCTAssertEqual(create.api, "SYNO.DownloadStation.Task")
        XCTAssertEqual(create.parameters["uri"], "https://a.com/1,https://a.com/2")
        XCTAssertNil(create.parameters["destination"])
    }

    func testDSM6UsesLegacyAPIDirectly() async throws {
        let nas = MockNAS()
        nas.hasDS2 = false
        let service = try await loggedInService(nas)
        try await service.perform(.pause, ids: ["dbid_1", "dbid_2"])
        let call = try XCTUnwrap(nas.calls.last)
        XCTAssertEqual(call.api, "SYNO.DownloadStation.Task")
        XCTAssertEqual(call.request.url.path, "/webapi/DownloadStation/task.cgi")
        XCTAssertEqual(call.parameters["id"], "dbid_1,dbid_2")
    }

    func testDecodesDS2AndDS1TaskLists() throws {
        let ds2 = #"""
        {"tasks":[{"id":"dbid_10","title":"Film.mkv","size":2000,"status":2,"type":"https",
          "additional":{"detail":{"destination":"video","uri":"https://1fichier.com/?x","create_time":1700000000},
                        "transfer":{"size_downloaded":500,"speed_download":100}}}],"total":1}
        """#
        let task = try XCTUnwrap(DownloadStationService.decodeTasks(Data(ds2.utf8)).first)
        XCTAssertEqual(task.status, .downloading)
        XCTAssertEqual(task.progress, 0.25)
        XCTAssertEqual(task.estimatedTimeRemaining, 15)
        XCTAssertEqual(task.destination, "video")
        XCTAssertEqual(task.createdAt, Date(timeIntervalSince1970: 1_700_000_000))

        let ds1 = #"""
        {"offset":0,"tasks":[{"id":"dbid_1","title":"Archive.rar","size":"1000","status":"error",
          "status_extra":{"error_detail":"broken_link"},
          "additional":{"transfer":{"size_downloaded":"0","speed_download":"0"}}}],"total":1}
        """#
        let legacy = try XCTUnwrap(DownloadStationService.decodeTasks(Data(ds1.utf8)).first)
        XCTAssertEqual(legacy.status, .error)
        XCTAssertEqual(legacy.statusDetail, "broken_link")
        XCTAssertEqual(legacy.size, 1000)
        XCTAssertEqual(legacy.progress, 0)
    }

    func testEnvelopeErrors() {
        XCTAssertThrowsError(try SynologyClient.unwrap(Data("<html>".utf8), api: "x")) {
            XCTAssertEqual($0 as? SynologyError, .invalidResponse)
        }
        XCTAssertThrowsError(try SynologyClient.unwrap(Data(#"{"success":false,"error":{"code":403}}"#.utf8), api: SynologyAPI.downloadStation2Task)) {
            XCTAssertEqual($0 as? SynologyError, .destinationMissing)
        }
    }
}

final class DefaultDestinationTests: XCTestCase {
    func testEmptyDestinationIsOmitted() async throws {
        let nas = MockNAS()
        let client = SynologyClient(baseURL: URL(string: "https://nas:5001")!, transport: nas)
        _ = try await client.login(account: "a", password: "secret", deviceToken: "DID-OK", deviceName: "x")
        try await DownloadStationService(client: client).createTasks(urls: ["https://a.com/f.zip"], destination: "")
        let create = try XCTUnwrap(nas.calls.last)
        XCTAssertEqual(create.api, "SYNO.DownloadStation2.Task")
        XCTAssertNil(create.parameters["destination"])
    }
}

final class TaskListFormatTests: XCTestCase {
    func testDSM7SingularKeyAndLossyDecoding() throws {
        let ds2 = #"{"offset":0,"total":2,"task":[{"id":"dbid_1","title":"A.zip","size":10,"status":2},{"broken":true}]}"#
        let tasks = try DownloadStationService.decodeTasks(Data(ds2.utf8))
        XCTAssertEqual(tasks.map(\.id), ["dbid_1"], "la tâche illisible est ignorée, pas toute la liste")

        let unreadable = #"{"total":3,"items":[{}]}"#
        XCTAssertThrowsError(try DownloadStationService.decodeTasks(Data(unreadable.utf8))) {
            guard case SynologyError.unexpectedFormat? = $0 as? SynologyError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try DownloadStationService.decodeTasks(Data(#"{"total":0,"task":[]}"#.utf8)), [])
    }

    func testActivityLogRedactsSecrets() async throws {
        ActivityLog.shared.clear()
        let nas = MockNAS()
        let client = SynologyClient(baseURL: URL(string: "https://nas:5001")!, transport: nas)
        _ = try await client.login(account: "admin", password: "secret", otpCode: "123456", deviceToken: "DID-OK", deviceName: "Mac")
        let text = ActivityLog.shared.export()
        XCTAssertTrue(text.contains("SYNO.API.Auth.login"))
        XCTAssertTrue(text.contains("account=admin"))
        XCTAssertFalse(text.contains("secret"))
        XCTAssertFalse(text.contains("123456"))
        XCTAssertFalse(text.contains("SID-1"))
        XCTAssertFalse(text.contains("DID-OK"))
        XCTAssertTrue(text.contains("passwd=•••"))
    }
}
