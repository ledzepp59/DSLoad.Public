import Foundation

/// Journal technique des échanges avec les NAS (les 300 derniers), pour comprendre un
/// problème à distance. Mots de passe, codes OTP, sessions et jetons sont masqués.
public final class ActivityLog: @unchecked Sendable {
    public static let shared = ActivityLog()

    public struct Entry: Identifiable, Sendable, Equatable {
        public var id = UUID()
        public var date: Date
        public var host: String
        public var api: String
        public var method: String
        public var version: Int
        public var succeeded: Bool
        public var outcome: String
        public var duration: TimeInterval
        public var request: String
        public var response: String
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private let capacity = 300

    public init() {}

    public var all: [Entry] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    public func clear() {
        lock.lock(); entries.removeAll(); lock.unlock()
    }

    public func record(_ entry: Entry) {
        lock.lock()
        entries.append(entry)
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
        lock.unlock()
    }

    /// Événement local (Trousseau, jeton d'appareil…), affiché parmi les échanges.
    public func note(_ host: String, _ what: String, succeeded: Bool, _ detail: String) {
        record(Entry(date: Date(), host: host, api: "DSLoad", method: what, version: 0, succeeded: succeeded,
                     outcome: detail, duration: 0, request: "", response: ""))
    }

    /// Texte à copier-coller pour l'analyse.
    /// - Parameter skipRefreshes: sans les relevés réussis (« list »), qui noient le reste.
    public func export(skipRefreshes: Bool = true) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let entries = skipRefreshes ? all.filter { !($0.method == "list" && $0.succeeded && !$0.api.contains("FileStation")) } : all
        return entries.map { entry in
            """
            [\(formatter.string(from: entry.date))] \(entry.host) \(entry.api).\(entry.method) v\(entry.version) — \(entry.outcome) (\(Int(entry.duration * 1000)) ms)
              requête : \(entry.request)
              réponse : \(entry.response)
            """
        }.joined(separator: "\n")
    }

    // MARK: Masquage

    static let sensitiveParameters: Set<String> = ["passwd", "otp_code", "_sid", "device_id", "password", "SynoToken"]

    static func describe(_ parameters: [(String, String)]) -> String {
        parameters
            .filter { !["api", "method", "version"].contains($0.0) }
            .map { sensitiveParameters.contains($0.0) ? "\($0.0)=•••" : "\($0.0)=\($0.1)" }
            .joined(separator: "&")
    }

    static func redact(_ body: String, limit: Int = 3000) -> String {
        var text = body
        for key in ["sid", "did", "synotoken", "device_id", "passwd", "token"] {
            text = text.replacingOccurrences(
                of: #""\#(key)"\s*:\s*"[^"]*""#,
                with: "\"\(key)\":\"•••\"",
                options: [.regularExpression, .caseInsensitive]
            )
        }
        text = text.replacingOccurrences(of: "\n", with: " ")
        return text.count > limit ? String(text.prefix(limit)) + "… (\(text.count) caractères)" : text
    }
}
