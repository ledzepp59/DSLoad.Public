import DSLoadKit
import UIKit
import UserNotifications

/// Spécificités iOS appelées depuis le code partagé.
@MainActor
enum PlatformBridge {
    /// Pastille sur l'icône de l'app : nombre de téléchargements actifs.
    static func updateBadge(activeCount: Int) {
        UNUserNotificationCenter.current().setBadgeCount(activeCount) { _ in }
    }

    static func bringToFront() {}

    /// Sur iPhone, le presse-papiers n'est lu qu'au premier plan : pas de notification.
    static var isFrontmost: Bool { true }

    static func copy(_ string: String) {
        UIPasteboard.general.string = string
    }

    /// Lire le presse-papiers déclenche une alerte de confidentialité sur iOS : on se contente
    /// de demander au système s'il contient probablement un lien (sans alerte). Le contenu
    /// est ensuite collé par l'utilisateur via `PasteButton`, qui ne déclenche pas d'alerte.
    static func clipboardProbablyHasLink() async -> Bool {
        let pasteboard = UIPasteboard.general
        guard pasteboard.hasURLs || pasteboard.hasStrings else { return false }
        guard let detected = try? await pasteboard.detectedPatterns(for: [\.probableWebURL]) else { return false }
        return detected.contains(\UIPasteboard.DetectedValues.probableWebURL)
    }
}
