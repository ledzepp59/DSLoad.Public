import Foundation

public enum SynologyAPI {
    public static let info = "SYNO.API.Info"
    public static let auth = "SYNO.API.Auth"
    public static let downloadStation2Task = "SYNO.DownloadStation2.Task"
    public static let downloadStationTask = "SYNO.DownloadStation.Task"
    public static let fileStationList = "SYNO.FileStation.List"
    public static let fileStationSearch = "SYNO.FileStation.Search"
    public static let fileStationExtract = "SYNO.FileStation.Extract"
    public static let fileStationCopyMove = "SYNO.FileStation.CopyMove"
    public static let dsmInfo = "SYNO.DSM.Info"
}

/// Description d'une API renvoyée par `SYNO.API.Info`.
public struct APIDescriptor: Codable, Sendable, Equatable {
    public var path: String
    public var minVersion: Int
    public var maxVersion: Int

    public init(path: String, minVersion: Int, maxVersion: Int) {
        self.path = path
        self.minVersion = minVersion
        self.maxVersion = maxVersion
    }

    /// Choisit la version la plus haute supportée à la fois par le NAS et par DSLoad.
    func version(preferred: ClosedRange<Int>) -> Int? {
        let low = max(minVersion, preferred.lowerBound)
        let high = min(maxVersion, preferred.upperBound)
        return low <= high ? high : nil
    }
}

public struct LoginResult: Sendable, Equatable {
    public var sid: String
    /// Jeton d'appareil, présent quand `enable_device_token=yes` a été accepté.
    public var deviceToken: String?
}

/// Client bas niveau de la Web API DSM, pour une adresse donnée.
public actor SynologyClient {
    public let baseURL: URL
    private let transport: any HTTPTransport
    private let timeout: TimeInterval
    /// Délai de la découverte (`SYNO.API.Info`), qui sert aussi à départager les adresses :
    /// court sur le réseau local pour basculer vite vers l'accès distant.
    private let probeTimeout: TimeInterval
    private var descriptors: [String: APIDescriptor]?
    public private(set) var sid: String?

    public init(baseURL: URL, transport: any HTTPTransport, timeout: TimeInterval = 20, probeTimeout: TimeInterval? = nil) {
        self.baseURL = baseURL
        self.transport = transport
        self.timeout = timeout
        self.probeTimeout = probeTimeout ?? timeout
    }

    // MARK: Découverte

    @discardableResult
    public func discover() async throws -> [String: APIDescriptor] {
        if let descriptors { return descriptors }
        let query = [SynologyAPI.auth, SynologyAPI.downloadStation2Task, SynologyAPI.downloadStationTask,
                     SynologyAPI.fileStationList, SynologyAPI.fileStationSearch, SynologyAPI.fileStationExtract, SynologyAPI.fileStationCopyMove,
                     SynologyAPI.dsmInfo]
            .joined(separator: ",")
        let data = try await perform(
            path: "query.cgi", api: SynologyAPI.info, version: 1, method: "query",
            parameters: [("query", query)], method: .get, timeout: probeTimeout
        )
        let result = try JSONDecoder().decode([String: APIDescriptor].self, from: data)
        descriptors = result
        return result
    }

    public func descriptor(for api: String) async throws -> APIDescriptor? {
        try await discover()[api]
    }

    // MARK: Authentification

    /// Ouvre une session. Envoyé en POST pour que le mot de passe n'apparaisse dans aucune URL.
    public func login(
        account: String,
        password: String,
        otpCode: String? = nil,
        deviceToken: String? = nil,
        deviceName: String
    ) async throws -> LoginResult {
        guard let descriptor = try await descriptor(for: SynologyAPI.auth),
              let version = descriptor.version(preferred: 3...7) else {
            throw SynologyError.apiUnavailable(SynologyAPI.auth)
        }
        var parameters: [(String, String)] = [
            ("account", account),
            ("passwd", password),
            ("session", "DownloadStation"),
            ("format", "sid"),
        ]
        let hasOTP = !(otpCode ?? "").isEmpty
        let hasToken = !(deviceToken ?? "").isEmpty
        if let otpCode, hasOTP {
            parameters.append(("otp_code", otpCode))
            // Avec le code : demander à DSM d'enregistrer cet appareil comme « de confiance ».
            if version >= 6 { parameters.append(("enable_device_token", "yes")) }
        }
        if let deviceToken, hasToken, !hasOTP {
            // Ensuite : présenter seulement le jeton. Redemander l'enregistrement sans code
            // pousse DSM à exiger un nouvel OTP.
            parameters.append(("device_id", deviceToken))
        }
        if version >= 6, hasOTP || hasToken { parameters.append(("device_name", deviceName)) }

        let data = try await perform(path: descriptor.path, api: SynologyAPI.auth, version: version, method: "login", parameters: parameters, method: .post)

        // Selon la version de DSM, le jeton d'appareil revient sous « did » ou « device_id ».
        struct Payload: Decodable { var sid: String; var did: String?; var device_id: String? }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        sid = payload.sid
        let issued = [payload.did, payload.device_id].compactMap { $0 }.first { !$0.isEmpty }
        return LoginResult(sid: payload.sid, deviceToken: issued ?? deviceToken)
    }

    public func logout() async {
        guard let sid, let descriptor = try? await descriptor(for: SynologyAPI.auth) else { return }
        _ = try? await perform(
            path: descriptor.path, api: SynologyAPI.auth, version: 1, method: "logout",
            parameters: [("session", "DownloadStation"), ("_sid", sid)], method: .get
        )
        self.sid = nil
    }

    public func setSession(_ sid: String?) { self.sid = sid }

    /// APIs découvertes (pour réutiliser la session plus tard sans nouvelle découverte).
    public var knownDescriptors: [String: APIDescriptor]? { descriptors }

    /// Reprend une session ouverte précédemment (même NAS, même adresse).
    public func restore(sid: String, descriptors: [String: APIDescriptor]) {
        self.sid = sid
        self.descriptors = descriptors
    }

    // MARK: Appels

    /// Appelle une API authentifiée et renvoie le champ `data` brut (JSON).
    public func call(
        api: String,
        version: Int,
        method: String,
        parameters: [(String, String)] = [],
        httpMethod: HTTPRequest.Method = .post
    ) async throws -> Data {
        guard let descriptor = try await descriptor(for: api) else { throw SynologyError.apiUnavailable(api) }
        guard let sid else { throw SynologyError.sessionExpired }
        return try await perform(path: descriptor.path, api: api, version: version, method: method, parameters: parameters + [("_sid", sid)], method: httpMethod)
    }

    private func perform(
        path: String,
        api: String,
        version: Int,
        method apiMethod: String,
        parameters: [(String, String)],
        method httpMethod: HTTPRequest.Method,
        timeout requestTimeout: TimeInterval? = nil
    ) async throws -> Data {
        let timeout = requestTimeout ?? self.timeout
        let all = [("api", api), ("version", String(version)), ("method", apiMethod)] + parameters
        let body = FormEncoding.encode(all)
        let endpoint = baseURL.appendingPathComponent("webapi").appendingPathComponent(path)

        let request: HTTPRequest
        switch httpMethod {
        case .get, .head:
            guard let url = URL(string: endpoint.absoluteString + "?" + body) else { throw SynologyError.invalidResponse }
            request = HTTPRequest(method: .get, url: url, timeout: timeout)
        case .post:
            request = HTTPRequest(
                method: .post, url: endpoint,
                headers: ["Content-Type": "application/x-www-form-urlencoded; charset=utf-8"],
                body: Data(body.utf8), timeout: timeout
            )
        }

        let start = Date()
        var logged = ActivityLog.Entry(
            date: start, host: baseURL.host.map { "\($0):\(baseURL.port ?? 0)" } ?? "?", api: api, method: apiMethod,
            version: version, succeeded: false, outcome: "", duration: 0,
            request: ActivityLog.describe(parameters), response: ""
        )
        do {
            let response = try await transport.send(request)
            logged.response = ActivityLog.redact(String(decoding: response.body, as: UTF8.self))
            guard (200..<300).contains(response.statusCode) else { throw TransportError.httpStatus(response.statusCode) }
            let data = try Self.unwrap(response.body, api: api)
            logged.succeeded = true
            logged.outcome = "OK"
            logged.duration = Date().timeIntervalSince(start)
            ActivityLog.shared.record(logged)
            return data
        } catch {
            logged.outcome = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            if case let SynologyError.api(code, _) = error { logged.outcome += " [code \(code)]" }
            logged.duration = Date().timeIntervalSince(start)
            ActivityLog.shared.record(logged)
            throw error
        }
    }

    /// Décode l'enveloppe `{ "success": …, "data": …, "error": { "code": … } }`.
    static func unwrap(_ body: Data, api: String) throws -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let success = object["success"] as? Bool else {
            throw SynologyError.invalidResponse
        }
        guard success else {
            let code = (object["error"] as? [String: Any])?["code"] as? Int ?? 100
            throw SynologyError.from(code: code, api: api)
        }
        guard let data = object["data"], !(data is NSNull) else { return Data("{}".utf8) }
        return try JSONSerialization.data(withJSONObject: data, options: .fragmentsAllowed)
    }
}
