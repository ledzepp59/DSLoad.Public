import XCTest
@testable import DSLoadKit

final class LinkTests: XCTestCase {
    func testExtractsLinksFromMessyText() {
        let text = """
        Voici les liens :
        https://1fichier.com/?abc123def&af=999 (partie 1),
        <https://1fichier.com/?zzz456> et aussi https://example.com/file.zip.
        doublon : https://1fichier.com/?abc123def
        magnet:?xt=urn:btih:0123456789abcdef pas un lien : mailto:x@y.z
        """
        let links = LinkExtractor.links(in: text).map(\.absoluteString)
        XCTAssertEqual(links, [
            "https://1fichier.com/?abc123def",
            "https://1fichier.com/?zzz456",
            "https://example.com/file.zip",
            "magnet:?xt=urn:btih:0123456789abcdef",
        ])
    }

    func testOneFichierDetection() {
        XCTAssertTrue(LinkExtractor.isOneFichier(URL(string: "https://1fichier.com/?x")!))
        XCTAssertTrue(LinkExtractor.isOneFichier(URL(string: "https://www.dl4free.com/?x")!))
        XCTAssertFalse(LinkExtractor.isOneFichier(URL(string: "https://not1fichier.com/?x")!))
    }

    func testIncomingRequests() {
        let add = IncomingRequest.addURL(for: [URL(string: "https://1fichier.com/?a&b=c")!], nas: "Bureau")!
        XCTAssertEqual(IncomingRequest(url: add), .add(urls: [URL(string: "https://1fichier.com/?a")!], nas: "Bureau", destination: nil))
        XCTAssertEqual(IncomingRequest(url: URL(string: "dsload://inbox")!), .inbox)
        XCTAssertEqual(
            IncomingRequest(url: URL(string: "dsload:https://example.com/f.zip")!),
            .add(urls: [URL(string: "https://example.com/f.zip")!], nas: nil, destination: nil)
        )
        XCTAssertNil(IncomingRequest(url: URL(string: "dsload://add")!))
        XCTAssertNil(IncomingRequest(url: URL(string: "https://example.com")!))
    }

    func testSharedInboxRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = SharedInbox(directory: directory)
        let first = InboxItem(urls: [URL(string: "https://a.com/1")!], source: .safari, createdAt: Date(timeIntervalSince1970: 10))
        let second = InboxItem(urls: [URL(string: "https://a.com/2")!], source: .share, pageTitle: "Page", createdAt: Date(timeIntervalSince1970: 20))
        try inbox.post(second)
        try inbox.post(first)
        XCTAssertEqual(inbox.drain(), [first, second])
        XCTAssertEqual(inbox.drain(), [])
    }

    func testEndpointParsing() throws {
        let local = try XCTUnwrap(NASEndpoint(parsing: "192.168.1.10", kind: .local))
        XCTAssertEqual(local.displayString, "https://192.168.1.10:5001")
        let plain = try XCTUnwrap(NASEndpoint(parsing: "192.168.1.12:5000", kind: .local))
        XCTAssertEqual(plain.displayString, "http://192.168.1.12:5000")
        let remote = try XCTUnwrap(NASEndpoint(parsing: "https://monnas.synology.me:5443/webman", kind: .remote))
        XCTAssertEqual(remote.baseURL?.absoluteString, "https://monnas.synology.me:5443")
        XCTAssertNil(NASEndpoint(parsing: "nas:99999", kind: .local))
        XCTAssertNil(NASEndpoint(parsing: "  ", kind: .local))
    }

    func testDestinationNormalization() {
        XCTAssertEqual(NASConfiguration.normalizeDestination("/video//Films/ "), "video/Films")
        XCTAssertEqual(NASConfiguration.normalizeDestination(""), "")
    }

    func testStatusMapping() {
        XCTAssertEqual(DownloadTask.Status(code: 5), .finished)
        XCTAssertEqual(DownloadTask.Status(code: 105), .error)
        XCTAssertEqual(DownloadTask.Status(legacy: "filehosting_waiting"), .fileHostingWaiting)
        XCTAssertTrue(DownloadTask.Status.downloading.canPause)
        XCTAssertTrue(DownloadTask.Status.paused.canResume)
    }
}
