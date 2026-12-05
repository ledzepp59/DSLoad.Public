import DSLoadKit
import Foundation
import UserNotifications

/// Notifications locales : téléchargement terminé (avec bouton « Extraire sur le NAS »
/// pour les archives), échec, extraction terminée.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    nonisolated private static let completedArchiveCategory = "ARCHIVE_COMPLETED"
    nonisolated private static let extractAction = "EXTRACT"
    nonisolated private static let copiedCategory = "LINK_COPIED"
    nonisolated private static let sendAction = "SEND"
    nonisolated private static let chooseAction = "CHOOSE"

    private var configured = false

    func configure() {
        guard !configured else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let extract = UNNotificationAction(
            identifier: Self.extractAction,
            title: "Extraire sur le NAS",
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "doc.zipper")
        )
        let send = UNNotificationAction(
            identifier: Self.sendAction, title: "Envoyer au NAS", options: [],
            icon: UNNotificationActionIcon(systemImageName: "arrow.down.circle")
        )
        let choose = UNNotificationAction(
            identifier: Self.chooseAction, title: "Choisir le NAS…", options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "externaldrive")
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.completedArchiveCategory, actions: [extract], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.copiedCategory, actions: [send, choose], intentIdentifiers: [], options: []),
        ])
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    func notifyCompleted(task: DownloadTask, nas: NASConfiguration, offerExtraction: Bool) {
        let content = UNMutableNotificationContent()
        content.title = "Téléchargement terminé"
        content.subtitle = nas.name
        content.body = task.title
        content.sound = .default
        content.threadIdentifier = nas.id.uuidString
        content.userInfo = ["nasID": nas.id.uuidString, "taskID": task.id]
        if offerExtraction { content.categoryIdentifier = Self.completedArchiveCategory }
        post(content, id: "done-\(nas.id.uuidString)-\(task.id)")
    }

    func notifyFailed(task: DownloadTask, nas: NASConfiguration) {
        let content = UNMutableNotificationContent()
        content.title = "Échec du téléchargement"
        content.subtitle = nas.name
        content.body = [task.title, task.statusDetail.map(Self.describe)].compactMap { $0 }.joined(separator: " — ")
        content.sound = .default
        content.threadIdentifier = nas.id.uuidString
        post(content, id: "fail-\(nas.id.uuidString)-\(task.id)")
    }

    func notifyExtracted(title: String, nas: NASConfiguration) {
        let content = UNMutableNotificationContent()
        content.title = "Archive extraite"
        content.subtitle = nas.name
        content.body = title
        content.threadIdentifier = nas.id.uuidString
        post(content, id: "extract-\(UUID().uuidString)")
    }

    /// Lien de téléchargement copié pendant que DSLoad est en arrière-plan.
    func notifyCopied(_ links: [URL], defaultNAS: String?) {
        let content = UNMutableNotificationContent()
        content.title = links.count == 1 ? "Lien de téléchargement copié" : "\(links.count) liens de téléchargement copiés"
        let names = links.prefix(2).map { $0.lastPathComponent.isEmpty || $0.lastPathComponent == "/" ? ($0.host ?? $0.absoluteString) : $0.lastPathComponent }
        content.body = names.joined(separator: ", ") + (links.count > 2 ? "…" : "")
        if let defaultNAS { content.subtitle = "Envoyer au NAS : \(defaultNAS)" }
        content.categoryIdentifier = Self.copiedCategory
        content.userInfo = ["urls": links.map(\.absoluteString)]
        // Un même lien recopié remplace la notification au lieu d'en empiler une nouvelle.
        post(content, id: "copied-\(links.map(\.absoluteString).joined().hashValue)")
    }

    private func post(_ content: UNMutableNotificationContent, id: String) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }

    /// Traduit les codes d'erreur de Download Station les plus courants.
    static func describe(_ detail: String) -> String {
        switch detail {
        case "broken_link": "lien mort"
        case "destination_not_exist": "dossier de destination introuvable"
        case "destination_denied": "accès refusé au dossier"
        case "disk_full", "quota_reached": "espace disque insuffisant"
        case "unknown_host", "connection_refused", "timeout": "hébergeur injoignable"
        case "unauthorized", "premium_account_require", "account_require": "compte hébergeur requis (Download Station → Hébergement de fichiers)"
        case "file_not_exist", "file_deleted": "fichier supprimé chez l'hébergeur"
        case "download_limit", "torrent_limit", "try_it_later": "limite de l'hébergeur, réessayez plus tard"
        default: detail.replacingOccurrences(of: "_", with: " ")
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if response.notification.request.content.categoryIdentifier == Self.copiedCategory {
            let urls = (info["urls"] as? [String] ?? []).compactMap(URL.init(string:))
            guard !urls.isEmpty else { return }
            // Bouton « Envoyer » : envoi direct ; clic sur la notification ou « Choisir » : fenêtre d'ajout.
            let direct = response.actionIdentifier == Self.sendAction
            await MainActor.run {
                if !direct { PlatformBridge.bringToFront() }
                AppModel.shared.sendFromNotification(urls, choose: !direct)
            }
            return
        }
        guard response.actionIdentifier == Self.extractAction,
              let nas = (info["nasID"] as? String).flatMap(UUID.init(uuidString:)),
              let task = info["taskID"] as? String else { return }
        await MainActor.run {
            AppModel.shared.extractFromNotification(nasID: nas, taskID: task)
        }
    }
}
