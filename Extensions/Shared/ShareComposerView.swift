import DSLoadKit
import SwiftUI
import UniformTypeIdentifiers

/// Lecture des éléments partagés (liens, texte) reçus par l'extension Partager.
enum ExtensionInput {
    static func links(from context: NSExtensionContext?) async -> (links: [URL], title: String?) {
        var texts: [String] = []
        var title: String?
        let items = context?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        for item in items {
            if title == nil { title = item.attributedContentText?.string ?? item.attributedTitle?.string }
            for provider in item.attachments ?? [] {
                for type in [UTType.url, UTType.plainText] where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                    if let value = try? await provider.loadItem(forTypeIdentifier: type.identifier) {
                        switch value {
                        case let url as URL: texts.append(url.absoluteString)
                        case let string as String: texts.append(string)
                        case let data as Data: texts.append(String(decoding: data, as: UTF8.self))
                        default: break
                        }
                    }
                }
            }
            if let text = item.attributedContentText?.string { texts.append(text) }
        }
        return (LinkExtractor.links(in: texts.joined(separator: "\n")), title)
    }
}

/// Interface de l'extension Partager : liens détectés, choix du NAS, envoi.
struct ShareComposerView: View {
    let links: [URL]
    let pageTitle: String?
    let onFinish: () -> Void

    @State private var settings = SharedEnvironment.loadSettings()
    @State private var nasID: UUID?
    @State private var isSending = false
    @State private var result: String?
    @State private var succeeded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                Text("Envoyer vers DSLoad").font(.headline)
                Spacer()
            }

            if links.isEmpty {
                Text("Aucun lien trouvé dans ce que vous partagez.")
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(links.prefix(6), id: \.self) { link in
                        Label(link.absoluteString, systemImage: LinkExtractor.isOneFichier(link) ? "1.circle.fill" : "link")
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .font(.callout)
                    }
                    if links.count > 6 {
                        Text("… et \(links.count - 6) autre(s)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if settings.nasList.count > 1 {
                    Picker("NAS", selection: $nasID) {
                        Text("Automatique (\(settings.defaultNAS?.name ?? "—"))").tag(UUID?.none)
                        ForEach(settings.nasList) { nas in Text(nas.name).tag(Optional(nas.id)) }
                    }
                }
            }

            if let result {
                Label(result, systemImage: succeeded ? "checkmark.circle.fill" : "clock.fill")
                    .foregroundStyle(succeeded ? .green : .orange)
                    .font(.callout)
            }

            HStack {
                Spacer()
                Button("Annuler", role: .cancel, action: onFinish)
                    .keyboardShortcut(.cancelAction)
                Button {
                    Task { await send() }
                } label: {
                    if isSending { ProgressView().controlSize(.small) } else { Text(links.count > 1 ? "Envoyer \(links.count) liens" : "Envoyer") }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(links.isEmpty || isSending || result != nil)
            }
        }
        .padding(20)
        .frame(minWidth: 360)
    }

    private func send() async {
        if SharedEnvironment.handsOffToApp {
            succeeded = SharedEnvironment.handOff(links)
            result = succeeded ? "Liens transmis à DSLoad." : "Liens illisibles."
            try? await Task.sleep(nanoseconds: 800_000_000)
            onFinish()
            return
        }
        isSending = true
        let outcome = await QuickSender.send(links, nasID: nasID, source: .share, pageTitle: pageTitle)
        isSending = false
        if case .sent = outcome { succeeded = true }
        result = QuickSender.message(for: outcome)
        try? await Task.sleep(nanoseconds: succeeded ? 1_200_000_000 : 3_000_000_000)
        onFinish()
    }
}
