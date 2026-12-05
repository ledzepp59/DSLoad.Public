import AppIntents
import DSLoadKit
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - NAS

struct NASEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "NAS"
    static let defaultQuery = NASQuery()

    var id: UUID
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct NASQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [NASEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [NASEntity] { all() }

    private func all() -> [NASEntity] {
        SharedEnvironment.loadSettings().nasList.map { NASEntity(id: $0.id, name: $0.name) }
    }
}

// MARK: - Envoi

struct SendLinksIntent: AppIntent {
    static let title: LocalizedStringResource = "Envoyer vers DSLoad"
    static let description = IntentDescription("Envoie un ou plusieurs liens (1fichier, http, magnet…) vers Download Station.")

    @Parameter(title: "Liens", description: "Texte contenant un ou plusieurs liens.")
    var text: String

    @Parameter(title: "NAS", description: "Par défaut : NAS par défaut, ou celui désigné par les règles de rangement.")
    var nas: NASEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Envoyer \(\.$text) vers \(\.$nas)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let links = LinkExtractor.links(in: text)
        let outcome = await QuickSender.send(links, nasID: nas?.id, source: .app)
        return .result(dialog: IntentDialog(stringLiteral: QuickSender.message(for: outcome)))
    }
}

struct SendClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Envoyer le presse-papiers vers DSLoad"
    static let description = IntentDescription("Envoie les liens présents dans le presse-papiers.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let text = await MainActor.run { () -> String in
            #if os(macOS)
            return NSPasteboard.general.string(forType: .string) ?? ""
            #else
            return UIPasteboard.general.string ?? ""
            #endif
        }
        let links = LinkExtractor.links(in: text)
        let outcome = await QuickSender.send(links, source: .app)
        return .result(dialog: IntentDialog(stringLiteral: QuickSender.message(for: outcome)))
    }
}

// MARK: - Suivi

struct DownloadStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "État des téléchargements"
    static let description = IntentDescription("Indique les téléchargements en cours sur vos NAS.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<Int> {
        let model = AppModel.shared
        await model.refreshAll()
        let active = model.activeItems
        guard !active.isEmpty else {
            return .result(value: 0, dialog: "Aucun téléchargement en cours.")
        }
        var sentence = active.count == 1 ? "Un téléchargement en cours" : "\(active.count) téléchargements en cours"
        sentence += ", à \(Formatting.speed(model.totalSpeed))."
        if let lead = active.max(by: { ($0.task.progress ?? 0) < ($1.task.progress ?? 0) }),
           let progress = lead.task.progress {
            sentence += " « \(lead.task.title) » est à \(Formatting.percent(progress))"
            if let remaining = lead.task.estimatedTimeRemaining {
                sentence += ", encore \(Formatting.duration(remaining))"
            }
            sentence += "."
        }
        return .result(value: active.count, dialog: IntentDialog(stringLiteral: sentence))
    }
}

struct PauseAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Tout mettre en pause"
    static let description = IntentDescription("Met en pause tous les téléchargements de tous les NAS.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        await model.refreshAll()
        let count = model.activeItems.count
        await model.pauseAll()
        return .result(dialog: IntentDialog(stringLiteral: count == 0 ? "Rien à mettre en pause." : "\(count) téléchargement(s) mis en pause."))
    }
}

struct ResumeAllIntent: AppIntent {
    static let title: LocalizedStringResource = "Tout reprendre"
    static let description = IntentDescription("Reprend tous les téléchargements en pause.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let model = AppModel.shared
        await model.refreshAll()
        await model.resumeAll()
        return .result(dialog: "Téléchargements repris.")
    }
}

// MARK: - Phrases Siri / Spotlight

struct DSLoadShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SendClipboardIntent(),
            phrases: [
                "Envoyer le presse-papiers vers \(.applicationName)",
                "Télécharger le lien copié avec \(.applicationName)",
            ],
            shortTitle: "Envoyer le presse-papiers",
            systemImageName: "doc.on.clipboard"
        )
        AppShortcut(
            intent: DownloadStatusIntent(),
            phrases: [
                "Où en sont mes téléchargements \(.applicationName)",
                "État des téléchargements \(.applicationName)",
            ],
            shortTitle: "État des téléchargements",
            systemImageName: "arrow.down.circle"
        )
        AppShortcut(
            intent: PauseAllIntent(),
            phrases: ["Mettre en pause les téléchargements \(.applicationName)"],
            shortTitle: "Tout mettre en pause",
            systemImageName: "pause.circle"
        )
        AppShortcut(
            intent: SendLinksIntent(),
            phrases: ["Envoyer des liens avec \(.applicationName)"],
            shortTitle: "Envoyer des liens",
            systemImageName: "link"
        )
    }
}
