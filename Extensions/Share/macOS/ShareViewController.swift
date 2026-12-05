import AppKit
import DSLoadKit
import SwiftUI

/// Extension « Partager » sur macOS.
final class ShareViewController: NSViewController {
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 220))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        Task { @MainActor in
            let input = await ExtensionInput.links(from: extensionContext)
            let root = ShareComposerView(links: input.links, pageTitle: input.title) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            }
            let hosting = NSHostingView(rootView: root)
            hosting.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: view.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            preferredContentSize = hosting.fittingSize
        }
    }
}
