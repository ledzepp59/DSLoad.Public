import Foundation

/// Demande reçue via le schéma d'URL `dsload://`.
///
/// - `dsload://add?url=<lien encodé>[&url=…][&nas=<nom ou UUID>][&dest=<dossier>]`
/// - `dsload://inbox` : des liens attendent dans la boîte partagée (App Group).
/// - `dsload:https://1fichier.com/?abc` : forme courte, un seul lien.
public enum IncomingRequest: Equatable, Sendable {
    case add(urls: [URL], nas: String?, destination: String?)
    case inbox

    public static let scheme = "dsload"

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        let raw = url.absoluteString
        let afterScheme = String(raw.dropFirst(Self.scheme.count + 1))

        if !afterScheme.hasPrefix("//") {
            let links = LinkExtractor.links(in: afterScheme.removingPercentEncoding ?? afterScheme)
            guard !links.isEmpty else { return nil }
            self = .add(urls: links, nas: nil, destination: nil)
            return
        }

        switch url.host?.lowercased() {
        case "inbox":
            self = .inbox
        case "add":
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let urls = items.filter { $0.name == "url" }
                .compactMap(\.value)
                .flatMap { LinkExtractor.links(in: $0) }
            guard !urls.isEmpty else { return nil }
            self = .add(
                urls: urls,
                nas: items.first { $0.name == "nas" }?.value,
                destination: items.first { $0.name == "dest" }?.value
            )
        default:
            return nil
        }
    }

    public static func addURL(for links: [URL], nas: String? = nil) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "add"
        var items = links.map { URLQueryItem(name: "url", value: $0.absoluteString) }
        if let nas { items.append(URLQueryItem(name: "nas", value: nas)) }
        components.queryItems = items
        return components.url
    }
}
