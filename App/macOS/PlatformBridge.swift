import AppKit
import DSLoadKit

/// Spécificités macOS appelées depuis le code partagé.
@MainActor
enum PlatformBridge {
    /// Pastille sur l'icône du Dock : nombre de téléchargements actifs.
    static func updateBadge(activeCount: Int) {
        NSApp?.dockTile.badgeLabel = activeCount > 0 ? "\(activeCount)" : nil
    }

    /// DSLoad est-il l'app au premier plan ?
    static var isFrontmost: Bool { NSApp?.isActive ?? false }

    static func bringToFront() {
        NSApp?.activate()
        if let window = NSApp?.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            window.makeKeyAndOrderFront(nil)
        } else if let url = URL(string: "dsload://show") {
            // Fenêtre fermée (DSLoad tourne dans la barre des menus) : ouvrir notre propre URL
            // fait rouvrir la fenêtre principale par SwiftUI.
            NSWorkspace.shared.open(url)
        }
    }

    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    static var clipboardString: String? { NSPasteboard.general.string(forType: .string) }
}

/// Les Live Activities n'existent pas sur macOS.
@MainActor
final class LiveActivityController {
    static let shared = LiveActivityController()
    func update(with snapshot: DownloadsSnapshot) {}
}
