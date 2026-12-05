import DSLoadKit
import SwiftUI

struct TaskListView: View {
    @Environment(AppModel.self) private var model
    @State private var selection = Set<TaskItem.ID>()
    @State private var showingLog = false
    #if os(iOS)
    @State private var clipboardHasLink = false
    #endif

    var body: some View {
        @Bindable var model = model
        let items = model.visibleItems

        List(selection: $selection) {
            banners
            ForEach(items) { item in
                TaskRow(item: item, extraction: model.extractions[item.id])
                    .tag(item.id)
                    #if os(iOS)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            Task { await model.perform(.delete, on: [item]) }
                        } label: { Label("Supprimer", systemImage: "trash") }
                        if item.task.status.canPause {
                            Button {
                                Task { await model.perform(.pause, on: [item]) }
                            } label: { Label("Pause", systemImage: "pause.fill") }
                            .tint(.orange)
                        } else if item.task.status.canResume {
                            Button {
                                Task { await model.perform(.resume, on: [item]) }
                            } label: { Label("Reprendre", systemImage: "play.fill") }
                            .tint(.green)
                        }
                    }
                    .swipeActions(edge: .leading) {
                        if item.task.status.isComplete, ExtractionService.isExtractableArchive(item.task.title) {
                            Button {
                                Task { await model.extract(item) }
                            } label: { Label("Extraire", systemImage: "doc.zipper") }
                            .tint(.indigo)
                        }
                    }
                    #endif
            }
        }
        .contextMenu(forSelectionType: TaskItem.ID.self) { ids in
            TaskActionsMenu(items: items.filter { ids.contains($0.id) })
        }
        #if os(macOS)
        .onDeleteCommand {
            let targets = items.filter { selection.contains($0.id) }
            Task { await model.perform(.delete, on: targets) }
        }
        #endif
        .overlay {
            if items.isEmpty { emptyState }
        }
        .animation(.default, value: items.map(\.id))
        .navigationTitle(title)
        #if os(macOS)
        .navigationSubtitle(subtitle)
        #endif
        .searchable(text: $model.searchText, prompt: "Rechercher un fichier")
        .refreshable { await model.refreshAll() }
        .sheet(isPresented: $showingLog) { ActivityLogView() }
        .toolbar { toolbar }
        #if os(iOS)
        .task(id: model.isInForeground) {
            clipboardHasLink = model.settings.watchClipboard ? await PlatformBridge.clipboardProbablyHasLink() : false
        }
        #endif
    }

    // MARK: Bandeaux

    @ViewBuilder
    private var banners: some View {
        #if os(iOS)
        // Sur iPhone la barre latérale est masquée : le débit total s'affiche en tête de liste.
        if !model.activeItems.isEmpty {
            SpeedSummary(activeCount: model.activeItems.count, speed: model.totalSpeed)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .selectionDisabled()
        }
        #endif
        if let reason = model.autoPauseReason {
            Banner(systemImage: "moon.zzz.fill", tint: .indigo, title: reason,
                   message: "Les téléchargements en cours sont en pause et reprendront automatiquement.") {
                Button("Reprendre maintenant") { model.overrideAutoPause() }
            }
        }
        if !model.clipboardLinks.isEmpty {
            Banner(
                systemImage: "doc.on.clipboard",
                tint: .accentColor,
                title: model.clipboardLinks.count == 1 ? "Un lien a été copié" : "\(model.clipboardLinks.count) liens ont été copiés",
                message: model.clipboardLinks.first?.host ?? ""
            ) {
                Button("Envoyer…") { model.sendClipboardLinks() }
                    .buttonStyle(.borderedProminent)
                Button("Ignorer") { model.clipboardLinks = [] }
            }
        }
        #if os(iOS)
        if clipboardHasLink && model.clipboardLinks.isEmpty {
            Banner(systemImage: "doc.on.clipboard", tint: .accentColor, title: "Un lien est dans le presse-papiers", message: "Collez-le pour l'envoyer au NAS.") {
                PasteButton(payloadType: String.self) { strings in
                    let links = LinkExtractor.links(in: strings.joined(separator: "\n"))
                    Task { @MainActor in
                        clipboardHasLink = false
                        model.receive(links, immediate: false)
                    }
                }
                .labelStyle(.titleAndIcon)
            }
        }
        #endif
        ForEach(nasNeedingAttention) { entry in
            NASAttentionBanner(nas: entry.nas, state: entry.state)
        }
    }

    private struct Attention: Identifiable {
        var nas: NASConfiguration
        var state: NASState
        var id: UUID { nas.id }
    }

    private var nasNeedingAttention: [Attention] {
        model.nasList.compactMap { nas in
            if case let .nas(id) = model.selection, id != nas.id { return nil }
            let state = model.state(nas.id)
            switch state.phase {
            case .needsLogin, .untrustedCertificate, .failed: return Attention(nas: nas, state: state)
            default: return nil
            }
        }
    }

    // MARK: États vides

    @ViewBuilder
    private var emptyState: some View {
        if !model.searchText.isEmpty {
            ContentUnavailableView.search(text: model.searchText)
        } else {
            ContentUnavailableView {
                Label(model.filter == .all ? "Aucun téléchargement" : "Rien ici", systemImage: model.filter.systemImage)
            } description: {
                Text("Glissez des liens ici, collez-les, ou envoyez-les depuis Safari avec l'extension DSLoad.")
            } actions: {
                Button("Ajouter des liens…") { model.compose() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: Barre d'outils

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Button {
                model.compose()
            } label: {
                Label("Ajouter des liens", systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: .command)
            .help("Ajouter des liens (⌘N)")
        }
        ToolbarItem {
            Menu {
                Picker("Afficher", selection: Binding(get: { model.filter }, set: { model.filter = $0 })) {
                    ForEach(TaskFilter.allCases) { filter in
                        Label("\(filter.title) (\(model.count(for: filter, nasID: model.selectedNASID)))", systemImage: filter.systemImage)
                            .tag(filter)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label(model.filter.title, systemImage: model.filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .help("Filtrer les téléchargements")
        }
        ToolbarItem {
            Menu {
                Button("Tout mettre en pause", systemImage: "pause.circle") { Task { await model.pauseAll() } }
                Button("Tout reprendre", systemImage: "play.circle") { Task { await model.resumeAll() } }
                Divider()
                Button("Retirer les tâches terminées", systemImage: "checkmark.circle.badge.xmark") {
                    Task { await model.clearCompleted() }
                }
                Divider()
                Button("Actualiser", systemImage: "arrow.clockwise") { Task { await model.refreshAll() } }
                Button("Journal technique…", systemImage: "list.bullet.rectangle") { showingLog = true }
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
        }
    }

    private var title: String {
        if case let .nas(id) = model.selection, let nas = model.configuration(id) { return nas.name }
        return "Téléchargements"
    }

    private var subtitle: String {
        let active = model.activeItems.count
        guard active > 0 else { return model.filter.title }
        return "\(active) en cours · \(Formatting.speed(model.totalSpeed))"
    }
}

// MARK: - Menu d'actions

struct TaskActionsMenu: View {
    @Environment(AppModel.self) private var model
    var items: [TaskItem]

    var body: some View {
        if items.contains(where: { $0.task.status.canResume }) {
            Button("Reprendre", systemImage: "play.fill") { run(.resume) }
        }
        if items.contains(where: { $0.task.status.canPause }) {
            Button("Mettre en pause", systemImage: "pause.fill") { run(.pause) }
        }
        let archives = items.filter { $0.task.status.isComplete && ExtractionService.isExtractableArchive($0.task.title) }
        if !archives.isEmpty {
            Button("Extraire sur le NAS", systemImage: "doc.zipper") {
                for item in archives { Task { await model.extract(item) } }
            }
        }
        if items.count == 1, let item = items.first {
            if let uri = item.task.uri {
                Button("Copier le lien", systemImage: "link") { PlatformBridge.copy(uri) }
            }
            if let destination = item.task.destination {
                Button("Copier le chemin sur le NAS", systemImage: "folder") {
                    PlatformBridge.copy("/\(destination)/\(item.task.title)")
                }
            }
            if let uri = item.task.uri, let url = URL(string: uri), item.task.status == .error {
                Button("Renvoyer le lien", systemImage: "arrow.counterclockwise") {
                    Task {
                        await model.perform(.delete, on: [item])
                        await model.send([url], nasID: item.nasID, destination: item.task.destination)
                    }
                }
            }
        }
        Divider()
        Button("Supprimer", systemImage: "trash", role: .destructive) { run(.delete) }
    }

    private func run(_ action: DownloadStationService.Action) {
        Task { await model.perform(action, on: items) }
    }
}

// MARK: - Bandeaux

struct Banner<Actions: View>: View {
    var systemImage: String
    var tint: Color
    var title: String
    var message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(8).textSelection(.enabled)
                }
            }
            Spacer(minLength: 8)
            HStack { actions }
                .controlSize(.small)
        }
        .padding(12)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .listRowSeparator(.hidden)
        .selectionDisabled()
    }
}

/// NAS nécessitant une action : connexion avec code OTP, certificat à approuver, erreur.
struct NASAttentionBanner: View {
    @Environment(AppModel.self) private var model
    var nas: NASConfiguration
    var state: NASState
    @State private var showingCertificate = false

    var body: some View {
        switch state.phase {
        case .needsLogin:
            Banner(systemImage: "lock.shield", tint: .orange, title: "\(nas.name) : connexion requise",
                   message: "Un code de vérification en deux étapes sera demandé une seule fois.") {
                Button("Se connecter") { Task { await model.connect(nas.id) } }
                    .buttonStyle(.borderedProminent)
            }
        case let .untrustedCertificate(host, sha256):
            Banner(systemImage: "checkmark.shield", tint: .orange, title: "\(nas.name) : certificat non reconnu",
                   message: "\(host) utilise un certificat auto-signé.") {
                Button("Examiner…") { showingCertificate = true }
                    .buttonStyle(.borderedProminent)
            }
            .sheet(isPresented: $showingCertificate) {
                CertificateTrustView(nas: nas, host: host, sha256: sha256)
                    .environment(model)
            }
        case let .failed(message):
            Banner(systemImage: "wifi.exclamationmark", tint: .red, title: "\(nas.name) injoignable", message: message) {
                Button("Réessayer") { Task { await model.connect(nas.id) } }
            }
        default:
            EmptyView()
        }
    }
}
