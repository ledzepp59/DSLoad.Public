import Foundation

/// Un envoi groupé : ces liens partent vers ce NAS, dans ce dossier.
public struct DispatchPlan: Hashable, Sendable {
    public var nasID: UUID
    public var destination: String
    public var urls: [URL]
    /// Règle appliquée, si le rangement automatique a choisi la destination.
    public var ruleName: String?

    public init(nasID: UUID, destination: String, urls: [URL], ruleName: String? = nil) {
        self.nasID = nasID
        self.destination = destination
        self.urls = urls
        self.ruleName = ruleName
    }
}

/// Décide où part chaque lien (NAS + dossier), à partir des réglages et des règles.
/// Partagé par l'app, l'extension Safari, l'extension Partager et les raccourcis.
public enum LinkDispatcher {
    /// - Parameters:
    ///   - nasID: NAS choisi explicitement (sinon : règle, puis NAS par défaut).
    ///   - destination: dossier choisi explicitement (désactive les règles).
    ///   - fileNames: noms de fichiers connus (ex. via l'API 1fichier), par lien.
    public static func plan(
        urls: [URL],
        settings: AppSettings,
        nasID: UUID? = nil,
        destination: String? = nil,
        fileNames: [URL: String] = [:]
    ) -> [DispatchPlan] {
        guard let fallback = nasID.flatMap({ id in settings.nasList.first { $0.id == id } }) ?? settings.defaultNAS else { return [] }
        let explicitDestination = destination.map(NASConfiguration.normalizeDestination)
        var plans: [DispatchPlan] = []

        for url in urls {
            var target = fallback
            var folder = explicitDestination ?? fallback.defaultDestination
            var ruleName: String?

            if explicitDestination == nil, settings.rulesEnabled {
                let decision = Router.route(url: url, fileName: fileNames[url], rules: settings.rules)
                if let rule = decision.rule {
                    ruleName = rule.name
                    if nasID == nil, let id = decision.nasID, let ruled = settings.nasList.first(where: { $0.id == id }) {
                        target = ruled
                    }
                    folder = decision.destination ?? target.defaultDestination
                }
            }

            if let index = plans.firstIndex(where: { $0.nasID == target.id && $0.destination == folder && $0.ruleName == ruleName }) {
                plans[index].urls.append(url)
            } else {
                plans.append(DispatchPlan(nasID: target.id, destination: folder, urls: [url], ruleName: ruleName))
            }
        }
        return plans
    }

    /// Dossier où ranger un fichier terminé, si une règle s'applique à son vrai nom et qu'il
    /// n'y est pas déjà (cas typique : lien 1fichier dont le nom n'était pas connu à l'envoi).
    public static func relocation(for task: DownloadTask, on nas: NASConfiguration, settings: AppSettings) -> String? {
        // Un torrent encore en partage ne doit pas être déplacé (Download Station le lit encore).
        guard settings.rulesEnabled, task.status == .finished, let current = task.destination, let link = task.uri.flatMap(URL.init(string:)) ?? URL(string: "about:blank") else {
            return nil
        }
        let decision = Router.route(url: link, fileName: task.title, rules: settings.rules)
        guard decision.rule != nil, let folder = decision.destination else { return nil }
        // Une règle visant un autre NAS ne peut pas déplacer le fichier : on l'ignore ici.
        if let ruleNAS = decision.nasID, ruleNAS != nas.id { return nil }
        let normalizedCurrent = NASConfiguration.normalizeDestination(current)
        return normalizedCurrent.caseInsensitiveCompare(folder) == .orderedSame ? nil : folder
    }
}
