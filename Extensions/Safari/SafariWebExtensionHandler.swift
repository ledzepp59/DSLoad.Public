import DSLoadKit
import Foundation
import SafariServices
#if os(macOS)
import AppKit
#endif

/// Pont entre l'extension Safari (JavaScript) et DSLoad :
/// - `{ action: "config" }` → liste des NAS ;
/// - `{ action: "send", urls: [...], nas?: id, title?: "…" }` → envoi direct au NAS,
///   ou mise en attente dans la boîte partagée si l'envoi direct est impossible.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]

        Task {
            let response = await handle(message)
            let reply = NSExtensionItem()
            reply.userInfo = [SFExtensionMessageKey: response]
            context.completeRequest(returningItems: [reply], completionHandler: nil)
        }
    }

    private func handle(_ message: [String: Any]) async -> [String: Any] {
        switch message["action"] as? String {
        case "config" where Self.handsOffToApp:
            // Version non signée : l'extension ne voit pas les réglages de l'app.
            return ["nas": [], "defaultNAS": "", "viaApp": true]

        case "send" where Self.handsOffToApp:
            let raw = (message["urls"] as? [String] ?? []).joined(separator: "\n")
            let links = LinkExtractor.links(in: raw)
            guard !links.isEmpty else {
                return ["status": "empty", "message": QuickSender.message(for: .nothingToSend)]
            }
            guard SharedEnvironment.handOff(links) else {
                return ["status": "error", "message": "Liens illisibles."]
            }
            return ["status": "handedOff", "message": "Liens transmis à DSLoad."]

        case "config":
            let settings = SharedEnvironment.loadSettings()
            return [
                "nas": settings.nasList.map { ["id": $0.id.uuidString, "name": $0.name] },
                "defaultNAS": settings.defaultNAS?.id.uuidString ?? "",
            ]

        case "send":
            let raw = (message["urls"] as? [String] ?? []).joined(separator: "\n")
            let links = LinkExtractor.links(in: raw)
            let nasID = (message["nas"] as? String).flatMap(UUID.init(uuidString:))
            let settings = SharedEnvironment.loadSettings()
            let outcome: QuickSender.Outcome
            if settings.sendImmediately || !settings.nasList.isEmpty {
                outcome = await QuickSender.send(links, nasID: nasID, source: .safari, pageTitle: message["title"] as? String)
            } else {
                outcome = .notConfigured
            }
            if case .queued = outcome { openApp() }
            if case .notConfigured = outcome { openApp() }
            return ["status": Self.status(of: outcome), "message": QuickSender.message(for: outcome)]

        default:
            return ["status": "error", "message": "Action inconnue."]
        }
    }

    private static func status(of outcome: QuickSender.Outcome) -> String {
        switch outcome {
        case .sent: "sent"
        case .queued: "queued"
        case .nothingToSend: "empty"
        case .notConfigured: "notConfigured"
        }
    }

    private static var handsOffToApp: Bool { SharedEnvironment.handsOffToApp }

    /// Sur Mac, ouvre DSLoad pour qu'il traite les liens en attente (ex. code OTP à saisir).
    /// Sur iOS, une extension ne peut pas ouvrir son app : les liens attendent sa prochaine ouverture.
    private func openApp() {
        #if os(macOS)
        guard let url = URL(string: "dsload://inbox") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open(url, configuration: configuration)
        #endif
    }
}
