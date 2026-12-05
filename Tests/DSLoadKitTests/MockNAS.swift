import Foundation
@testable import DSLoadKit

/// Faux DSM en mémoire : enregistre les requêtes et répond selon des règles simples.
final class MockNAS: HTTPTransport, @unchecked Sendable {
    struct Call {
        var request: HTTPRequest
        var parameters: [String: String]
        var api: String { parameters["api"] ?? "" }
        var method: String { parameters["method"] ?? "" }
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return _calls }

    var hasDS2 = true
    var authMaxVersion = 7
    var validDeviceToken: String? = "DID-OK"
    var expectedOTP = "123456"
    var password = "secret"
    var sessionValid = true
    var ds2CreateErrorCode: Int?
    var unreachable = false
    /// Nombre de créations à faire échouer par un délai dépassé (après réception par le NAS).
    var createTimeouts = 0
    var tasksJSON = #"{"tasks":[],"total":0}"#
    /// Clé du jeton d'appareil dans la réponse de connexion (« did » ou « device_id » selon DSM).
    var deviceTokenKey = "did"
    /// Numéro de série renvoyé par SYNO.DSM.Info (nil : API absente).
    var serial: String?

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if unreachable { throw TransportError.unreachable("hors ligne") }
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
        let call = Call(request: request, parameters: parameters)
        record(call)
        if call.method == "create", consumeCreateTimeout() { throw TransportError.timedOut }
        return HTTPResponse(statusCode: 200, body: Data(respond(to: call).utf8))
    }

    private func respond(to call: Call) -> String {
        switch (call.api, call.method) {
        case ("SYNO.API.Info", "query"):
            var entries = [
                #""SYNO.API.Auth":{"path":"entry.cgi","minVersion":1,"maxVersion":\#(authMaxVersion)}"#,
                #""SYNO.DownloadStation.Task":{"path":"DownloadStation/task.cgi","minVersion":1,"maxVersion":3}"#,
            ]
            if serial != nil { entries.append(#""SYNO.DSM.Info":{"path":"entry.cgi","minVersion":1,"maxVersion":2}"#) }
            if hasDS2 { entries.append(#""SYNO.DownloadStation2.Task":{"path":"entry.cgi","minVersion":1,"maxVersion":2}"#) }
            return #"{"success":true,"data":{\#(entries.joined(separator: ","))}}"#
        case ("SYNO.API.Auth", "login"):
            guard call.parameters["passwd"] == password else { return error(400) }
            if call.parameters["enable_device_token"] == "yes", call.parameters["otp_code"] == nil { return error(403) }
            let deviceOK = validDeviceToken != nil && call.parameters["device_id"] == validDeviceToken
            if !deviceOK {
                guard let otp = call.parameters["otp_code"] else { return error(403) }
                guard otp == expectedOTP else { return error(404) }
            }
            sessionValid = true
            return #"{"success":true,"data":{"sid":"SID-1","\#(deviceTokenKey)":"\#(validDeviceToken ?? "DID-NEW")"}}"#
        case ("SYNO.API.Auth", "logout"):
            return #"{"success":true}"#
        default:
            guard sessionValid, call.parameters["_sid"] == "SID-1" else { return error(119) }
            if call.api == "SYNO.DownloadStation2.Task", call.method == "create", let code = ds2CreateErrorCode { return error(code) }
            if call.api == "SYNO.DSM.Info", let serial { return #"{"success":true,"data":{"model":"DS418","serial":"\#(serial)"}}"# }
            if call.method == "list" { return #"{"success":true,"data":\#(tasksJSON)}"# }
            return #"{"success":true,"data":{}}"#
        }
    }

    private func consumeCreateTimeout() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard createTimeouts > 0 else { return false }
        createTimeouts -= 1
        return true
    }

    private func record(_ call: Call) {
        lock.lock(); _calls.append(call); lock.unlock()
    }

    private func error(_ code: Int) -> String { #"{"success":false,"error":{"code":\#(code)}}"# }
}
