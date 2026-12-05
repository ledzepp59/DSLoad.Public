import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Requête HTTP minimale, indépendante de `URLSession` pour pouvoir être simulée dans les tests.
public struct HTTPRequest: Sendable, Equatable {
    public enum Method: String, Sendable { case get = "GET", post = "POST", head = "HEAD" }

    public var method: Method
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public var timeout: TimeInterval

    public init(method: Method = .get, url: URL, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval = 30) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct HTTPResponse: Sendable {
    public var statusCode: Int
    public var body: Data
    /// En-têtes, noms en minuscules.
    public var headers: [String: String]

    public init(statusCode: Int, body: Data, headers: [String: String] = [:]) {
        self.statusCode = statusCode
        self.body = body
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
    }
}

public enum TransportError: Error, Sendable, Equatable {
    /// Le serveur présente un certificat non reconnu. `sha256` est l'empreinte du certificat
    /// feuille (hexadécimal minuscule) que l'utilisateur peut choisir d'épingler.
    case untrustedCertificate(host: String, sha256: String)
    case unreachable(String)
    case timedOut
    case httpStatus(Int)
}

public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

/// Transport par défaut basé sur `URLSession`.
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession
    private let trust: CertificateTrustDelegate?

    /// - Parameter pinnedSHA256: empreintes SHA-256 de certificats auto-signés acceptés
    ///   en plus de la validation système (aucune désactivation globale de TLS).
    public init(pinnedSHA256: [String] = [], configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        #if canImport(Security) && canImport(CryptoKit)
        let delegate = CertificateTrustDelegate(pinnedSHA256: pinnedSHA256)
        self.trust = delegate
        self.session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        #else
        self.trust = nil
        self.session = URLSession(configuration: configuration)
        #endif
    }

    deinit { session.invalidateAndCancel() }

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: request.timeout)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for (key, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: key) }

        do {
            let (data, response) = try await data(for: urlRequest)
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            for (key, value) in http?.allHeaderFields ?? [:] {
                if let key = key as? String, let value = value as? String { headers[key] = value }
            }
            return HTTPResponse(statusCode: http?.statusCode ?? 0, body: data, headers: headers)
        } catch let error as URLError {
            if let host = request.url.host, let fingerprint = trust?.rejectedFingerprint(for: host) {
                throw TransportError.untrustedCertificate(host: host, sha256: fingerprint)
            }
            switch error.code {
            case .timedOut: throw TransportError.timedOut
            case .cancelled: throw CancellationError()
            default: throw TransportError.unreachable(NetworkDiagnosis.explain(error, url: request.url))
            }
        }
    }

    /// Requête annulable : si la tâche Swift est annulée (ex. une adresse plus rapide a répondu),
    /// la requête réseau l'est aussi au lieu d'attendre son délai.
    private func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let box = CancellableTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let response {
                        continuation.resume(returning: (data ?? Data(), response))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                box.set(task)
                task.resume()
            }
        } onCancel: {
            box.cancel()
        }
    }
}

private final class CancellableTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    func set(_ task: URLSessionDataTask) {
        lock.lock()
        self.task = task
        let cancelNow = cancelled
        lock.unlock()
        if cancelNow { task.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

#if !(canImport(Security) && canImport(CryptoKit))
/// Sous Linux il n'y a pas d'épinglage : la validation système seule s'applique.
final class CertificateTrustDelegate: NSObject, @unchecked Sendable {
    func rejectedFingerprint(for host: String) -> String? { nil }
}
#endif
