import DSLoadKit
import SwiftUI

/// Fenêtre d'ajout : on colle / dépose des liens, on voit où chacun partira, on envoie.
struct ComposerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let draft: ComposerDraft
    @State private var text: String
    @State private var nasID: UUID?
    @State private var destination: String
    @State private var useRules: Bool
    @State private var analysis: [URL: LinkAnalysis] = [:]
    @State private var deadLinks: Set<URL> = []
    /// Doublons que l'utilisateur veut quand même envoyer.
    @State private var forced: Set<URL> = []
    @State private var spaceChecks: [SpaceCheck] = []
    @State private var alternatives: [String: (nas: NASConfiguration, free: Int64)] = [:]
    @State private var isSending = false
    @State private var showingFolderPicker = false

    init(draft: ComposerDraft) {
        self.draft = draft
        _text = State(initialValue: draft.text)
        _nasID = State(initialValue: draft.nasID)
        _destination = State(initialValue: draft.destination ?? "")
        _useRules = State(initialValue: draft.destination == nil)
    }

    private var links: [URL] { LinkExtractor.links(in: text) }
    private var effectiveNAS: NASConfiguration? { nasID.flatMap(model.configuration) ?? model.settings.defaultNAS }

    private var plans: [DispatchPlan] {
        var settings = model.settings
        settings.rulesEnabled = settings.rulesEnabled && useRules && destination.isEmpty
        let names = analysis.compactMapValues(\.fileName)
        return LinkDispatcher.plan(
            urls: links.filter { !deadLinks.contains($0) && !isSkipped($0) },
            settings: settings,
            nasID: nasID,
            destination: destination.isEmpty ? nil : destination,
            fileNames: names
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .font(.system(.callout, design: .monospaced))
                        .frame(minHeight: 90, maxHeight: 160)
                        .scrollContentBackground(.hidden)
                    #if os(iOS)
                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in
                            text += (text.isEmpty ? "" : "\n") + strings.joined(separator: "\n")
                        }
                    }
                    #endif
                } header: {
                    Text(draft.pageTitle.map { "Liens de « \($0) »" } ?? "Liens")
                } footer: {
                    Text(linksFooter)
                }

                if !links.isEmpty {
                    Section("Aperçu") {
                        ForEach(links, id: \.self) { link in
                            LinkPreviewRow(
                                link: link,
                                analysis: analysis[link],
                                isDead: deadLinks.contains(link),
                                isSkipped: isSkipped(link),
                                target: target(for: link),
                                toggleForced: { forced.formSymmetricDifference([link]) }
                            )
                        }
                    }
                }

                if !spaceChecks.isEmpty {
                    Section("Espace libre") {
                        ForEach(spaceChecks) { check in
                            SpaceCheckRow(check: check, alternative: alternatives[check.id]) { nas in nasID = nas.id }
                        }
                    }
                }

                Section("Destination") {
                    Picker("NAS", selection: $nasID) {
                        Text("Par défaut (\(model.settings.defaultNAS?.name ?? "—"))").tag(UUID?.none)
                        ForEach(model.nasList) { nas in
                            Text(nas.name).tag(Optional(nas.id))
                        }
                    }
                    HStack {
                        TextField("Dossier", text: $destination, prompt: Text(effectiveNAS?.defaultDestination.nilIfEmpty ?? "Dossier par défaut de Download Station"))
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                        Button {
                            showingFolderPicker = true
                        } label: {
                            Label("Parcourir…", systemImage: "folder")
                        }
                        .disabled(effectiveNAS == nil)
                    }
                    if model.settings.rulesEnabled {
                        Toggle("Ranger automatiquement selon les règles", isOn: $useRules)
                            .disabled(!destination.isEmpty)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Ajouter")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await send() }
                    } label: {
                        if isSending {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(sendTitle)
                        }
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(plans.isEmpty || isSending)
                }
            }
            .sheet(isPresented: $showingFolderPicker) {
                if let nas = effectiveNAS {
                    FolderPickerView(nas: nas) { picked in destination = picked }
                        .environment(model)
                }
            }
            .task(id: links) { await inspectLinks() }
            .task(id: SpaceKey(plans: plans, sizes: knownSizes)) { await checkSpace() }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 480, idealHeight: 560)
        #endif
        .sensoryFeedback(.success, trigger: isSending) { old, new in !old && new }
    }

    private var sendTitle: String {
        let count = plans.reduce(0) { $0 + $1.urls.count }
        return count <= 1 ? "Envoyer" : "Envoyer (\(count))"
    }

    private var linksFooter: String {
        let count = links.count
        let oneFichier = links.filter(LinkExtractor.isOneFichier).count
        switch count {
        case 0: return "Collez un ou plusieurs liens (http, https, magnet, ed2k…). Le texte autour est ignoré."
        case 1: return oneFichier == 1 ? "1 lien 1fichier détecté." : "1 lien détecté."
        default: return "\(count) liens détectés" + (oneFichier > 0 ? ", dont \(oneFichier) 1fichier." : ".")
        }
    }

    private func target(for link: URL) -> String? {
        guard let plan = plans.first(where: { $0.urls.contains(link) }),
              let nas = model.configuration(plan.nasID) else { return nil }
        let folder = plan.destination.isEmpty ? "dossier par défaut" : plan.destination
        let rule = plan.ruleName.map { " (règle « \($0) »)" } ?? ""
        return "\(nas.name) › \(folder)\(rule)"
    }

    private var knownSizes: [URL: Int64] { analysis.compactMapValues(\.size) }

    /// Doublon gênant (même fichier, ou autre version en cours) : pas envoyé, sauf choix contraire.
    private func isSkipped(_ link: URL) -> Bool {
        analysis[link]?.blockingDuplicate != nil && !forced.contains(link)
    }

    /// Pour chaque lien : nom et taille (API 1fichier ou en-têtes HTTP), liens morts, puis
    /// recherche du fichier dans Download Station et sur les NAS.
    private func inspectLinks() async {
        // Liens premium 1fichier préparés tout de suite, en parallèle de l'analyse : l'envoi
        // n'aura plus à les attendre.
        let current = links
        async let premium: Void = model.preparePremiumLinks(current)
        await withTaskGroup(of: Void.self) { group in
            for link in links where analysis[link] == nil && !deadLinks.contains(link) {
                group.addTask { @MainActor in
                    let identity = await model.identify(link)
                    if identity.isDead {
                        deadLinks.insert(link)
                        return
                    }
                    analysis[link] = LinkAnalysis(fileName: identity.name, size: identity.size)
                    guard let name = identity.name else {
                        analysis[link]?.isComplete = true
                        return
                    }
                    let duplicates = await model.findDuplicates(of: name)
                    analysis[link]?.duplicates = duplicates
                    analysis[link]?.isComplete = true
                }
            }
        }
        await premium
    }

    private func checkSpace() async {
        let checks = await model.spaceChecks(for: plans, sizes: knownSizes)
        var found: [String: (nas: NASConfiguration, free: Int64)] = [:]
        for check in checks where check.isInsufficient {
            if let alternative = await model.alternative(for: check) { found[check.id] = alternative }
        }
        spaceChecks = checks
        alternatives = found
    }

    /// La fenêtre se ferme tout de suite : l'envoi continue en arrière-plan (une demande de code
    /// OTP peut alors s'afficher), et les liens qui n'ont pas pu partir y reviennent.
    private func send() async {
        let plans = self.plans
        let nasID = self.nasID
        isSending = true
        dismiss()
        let failed = await model.send(plans: plans)
        if !failed.isEmpty { model.restoreDraft(failed, nasID: nasID) }
    }
}

private struct SpaceKey: Hashable {
    var plans: [DispatchPlan]
    var sizes: [URL: Int64]
}

private struct LinkPreviewRow: View {
    var link: URL
    var analysis: LinkAnalysis?
    var isDead: Bool
    var isSkipped: Bool
    var target: String?
    var toggleForced: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(iconColor)
                .symbolRenderingMode(.hierarchical)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(analysis?.fileName ?? link.absoluteString)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(isDead || isSkipped)
                    .foregroundStyle(isSkipped ? .secondary : .primary)
                HStack(spacing: 6) {
                    if isDead {
                        Text("Lien mort : il ne sera pas envoyé").foregroundStyle(.red)
                    } else {
                        if let size = analysis?.size { Text(Formatting.bytes(size)) }
                        if let target, !isSkipped { Text("→ \(target)") }
                        if analysis?.isComplete == false {
                            ProgressView().controlSize(.mini)
                            Text("Recherche sur les NAS…")
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

                ForEach((analysis?.duplicates ?? []).prefix(2)) { match in
                    Label(match.summary, systemImage: match.kind == .identical ? "doc.on.doc.fill" : "film.stack")
                        .font(.caption)
                        .foregroundStyle(match.isBlocking ? Color.orange : Color.secondary)
                        .lineLimit(2)
                        .help(match.name)
                }
            }
            Spacer(minLength: 0)
            if analysis?.blockingDuplicate != nil {
                Button(isSkipped ? "Envoyer quand même" : "Ne pas envoyer", action: toggleForced)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            }
        }
    }

    private var icon: String {
        if isDead { return "link.badge.plus" }
        if isSkipped { return "doc.on.doc.fill" }
        if analysis?.duplicates.isEmpty == false { return "exclamationmark.circle.fill" }
        return LinkExtractor.isOneFichier(link) ? "1.circle.fill" : "link"
    }

    private var iconColor: Color {
        if isDead { return .red }
        if isSkipped || analysis?.duplicates.isEmpty == false { return .orange }
        return LinkExtractor.isOneFichier(link) ? .red : .accentColor
    }
}

/// Espace libre du dossier visé, avec une alerte et un autre NAS proposé s'il manque de la place.
private struct SpaceCheckRow: View {
    var check: SpaceCheck
    var alternative: (nas: NASConfiguration, free: Int64)?
    var choose: (NASConfiguration) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("\(check.nasName) › \(check.share)\(check.isGuessed ? " (dossier habituel)" : "")", systemImage: "internaldrive")
                Spacer()
                Text("\(Formatting.bytes(check.free)) libres")
                    .monospacedDigit()
                    .foregroundStyle(check.isInsufficient ? .red : (check.isTight ? .orange : .secondary))
            }
            if check.total > 0 {
                Gauge(value: min(Double(check.total), Double(check.total - check.free + check.needed)), in: 0...Double(check.total)) {
                    EmptyView()
                }
                .gaugeStyle(.accessoryLinearCapacity)
                .tint(check.isInsufficient ? .red : (check.isTight ? .orange : .accentColor))
            }
            if check.isInsufficient {
                Text("Pas assez de place : \(Formatting.bytes(check.needed)) à télécharger. Download Station s'arrêterait en erreur.")
                    .font(.caption)
                    .foregroundStyle(.red)
                if let alternative {
                    Button("Envoyer plutôt sur \(alternative.nas.name) (\(Formatting.bytes(alternative.free)) libres)") {
                        choose(alternative.nas)
                    }
                    .controlSize(.small)
                }
            } else if check.needed > 0 {
                Text("\(Formatting.bytes(check.needed)) à télécharger, il restera \(Formatting.bytes(check.free - check.needed)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
