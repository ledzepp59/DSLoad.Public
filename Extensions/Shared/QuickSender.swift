import DSLoadKit
import Foundation

/// Envoi rapide depuis une extension (Safari, Partager) ou un raccourci, sans ouvrir l'app :
/// on tente l'envoi direct au NAS ; en cas d'échec (OTP requis, NAS injoignable…), les liens
/// sont déposés dans la boîte de réception partagée et l'app les enverra à sa prochaine ouverture.
enum QuickSender {
    enum Outcome: Sendable {
        case sent(count: Int, summary: String)
        case queued(count: Int, reason: String)
        case nothingToSend
        case notConfigured
    }

    static func send(
        _ urls: [URL],
        nasID: UUID? = nil,
        source: InboxItem.Source,
        pageTitle: String? = nil
    ) async -> Outcome {
        guard !urls.isEmpty else { return .nothingToSend }
        let settings = SharedEnvironment.loadSettings()
        guard !settings.nasList.isEmpty else {
            _ = try? SharedEnvironment.inbox.post(InboxItem(urls: urls, source: source, pageTitle: pageTitle))
            return .notConfigured
        }

        let plans = LinkDispatcher.plan(urls: urls, settings: settings, nasID: nasID)
        let blocked = Set(DownloadsSnapshot.read(from: SharedEnvironment.containerURL).nasStatus.filter(\.needsLogin).map(\.name))
        let key = settings.oneFichierDirectLinks ? ((try? SharedEnvironment.secrets.string(for: .oneFichierAPIKey)) ?? nil) : nil
        enum SendResult { case sent(String), failed([URL], Error) }

        // Chaque NAS reçoit ses liens en parallèle, en reprenant la session déjà ouverte.
        let results = await withTaskGroup(of: SendResult.self) { group in
            for plan in plans {
                group.addTask {
                    guard let configuration = settings.nasList.first(where: { $0.id == plan.nasID }) else {
                        return .failed(plan.urls, SynologyError.noReachableEndpoint)
                    }
                    // L'app attend un code OTP ou un mot de passe pour ce NAS : ne pas multiplier les échecs.
                    guard !blocked.contains(configuration.name) else { return .failed(plan.urls, SynologyError.otpRequired) }
                    let connection = SharedEnvironment.headlessConnection(for: configuration)
                    defer { Task { await connection.release() } }
                    var links = plan.urls
                    if let key, !key.isEmpty, links.contains(where: LinkExtractor.isOneFichier) {
                        links = await OneFichierAPI(apiKey: key, transport: URLSessionTransport()).resolveDirectLinks(links, pause: 0.5).links
                    }
                    do {
                        try await connection.add(urls: links.map(\.absoluteString), destination: plan.destination, interactive: false)
                        return .sent(configuration.name)
                    } catch TransportError.timedOut {
                        // Le NAS a pu recevoir la tâche : la remettre en file créerait un doublon.
                        return .sent(configuration.name)
                    } catch {
                        return .failed(plan.urls, error)
                    }
                }
            }
            return await group.reduce(into: [SendResult]()) { $0.append($1) }
        }
        var sentNames: [String] = []
        var failed: [URL] = []
        var lastError: Error?
        for result in results {
            switch result {
            case let .sent(name): sentNames.append(name)
            case let .failed(urls, error):
                failed += urls
                lastError = error
            }
        }

        if !failed.isEmpty {
            _ = try? SharedEnvironment.inbox.post(InboxItem(urls: failed, source: source, pageTitle: pageTitle))
            let reason = (lastError as? LocalizedError)?.errorDescription ?? "Envoi différé."
            return .queued(count: failed.count, reason: reason)
        }
        let names = Array(Set(sentNames)).sorted().joined(separator: ", ")
        return .sent(count: urls.count, summary: names)
    }

    static func message(for outcome: Outcome) -> String {
        switch outcome {
        case let .sent(count, summary):
            count == 1 ? "Lien envoyé à \(summary)." : "\(count) liens envoyés à \(summary)."
        case let .queued(count, reason):
            "\(reason) \(count == 1 ? "Le lien sera envoyé" : "Les \(count) liens seront envoyés") à l'ouverture de DSLoad."
        case .nothingToSend:
            "Aucun lien à envoyer."
        case .notConfigured:
            "Ouvrez DSLoad pour configurer un NAS : les liens y sont en attente."
        }
    }
}
