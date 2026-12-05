import AppKit
import DSLoadKit

/// Garde DSLoad actif dans la barre des menus quand la fenêtre est fermée,
/// et surveille le presse-papiers pour proposer les liens copiés.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var clipboardTimer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in AppModel.shared.start() }
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        NSApp.servicesProvider = self
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Task { @MainActor in PlatformBridge.bringToFront() } }
        return true
    }

    private func checkClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        let text = pasteboard.string(forType: .string)
        Task { @MainActor in AppModel.shared.clipboardDidChange(text) }
    }

    /// Service macOS « Envoyer vers DSLoad » (menu Services sur une sélection de texte).
    @objc func sendToDSLoad(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let text = pasteboard.string(forType: .string) ?? ""
        let links = LinkExtractor.links(in: text)
        Task { @MainActor in AppModel.shared.receive(links) }
    }
}
