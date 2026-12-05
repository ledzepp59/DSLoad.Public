import DSLoadKit
import SwiftUI
import UIKit

/// Extension « Partager » sur iOS / iPadOS.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        Task { @MainActor in
            let input = await ExtensionInput.links(from: extensionContext)
            let root = ShareComposerView(links: input.links, pageTitle: input.title) { [weak self] in
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            }
            let hosting = UIHostingController(rootView: root)
            addChild(hosting)
            hosting.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(hosting.view)
            NSLayoutConstraint.activate([
                hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                hosting.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                hosting.view.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
            ])
            hosting.didMove(toParent: self)
        }
    }
}
