import DSLoadKit
import Foundation
import Observation
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Modèle central de l'app : réglages, connexions aux NAS, liste des tâches, envois,
/// post-traitement (rangement, extraction) et notifications.
@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    // MARK: État observé par l'interface

    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            settingsDidChange(from: oldValue)
        }
    }

    private(set) var states: [UUID: NASState] = [:]
    /// Données téléchargées par les NAS, jour par jour (écran « Consommation »).
    var usage = UsageLedger()
    var selection: SidebarItem? = .all
    var filter: TaskFilter = .all
    var searchText = ""
    var draft: ComposerDraft?
    var otpRequest: OTPRequest?
    var toast: Toast?
    /// Liens repérés dans le presse-papiers, proposés à l'envoi.
    var clipboardLinks: [URL] = []
    /// Extractions en cours (clé : identifiant de `TaskItem`), progression entre 0 et 1.
    private(set) var extractions: [String: Double] = [:]
    var isInForeground = true

    // MARK: Interne

    /// Mode démo (`-DSLoadDemo YES` ou `DSLOAD_DEMO=1`) : NAS simulés, rien n'est enregistré.
    static let isDemo = UserDefaults.standard.bool(forKey: "DSLoadDemo") || ProcessInfo.processInfo.environment["DSLOAD_DEMO"] == "1"

    @ObservationIgnored private(set) var secrets: any SecretStore
    @ObservationIgnored private let cloud = CloudSettingsSync()
    @ObservationIgnored private var applyingRemoteSettings = false
    @ObservationIgnored private let demoTransports: [UUID: DemoNAS]
    @ObservationIgnored private var connections: [UUID: NASConnection] = [:]
    @ObservationIgnored private var detectors: [UUID: TaskChangeDetector] = [:]
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var otpQueue: [(OTPRequest, CheckedContinuation<String?, Never>)] = []
    /// Tâches déjà post-traitées (notification, rangement, extraction), dans l'ordre.
    @ObservationIgnored private var postProcessed: [String]
    /// Tâches vues se terminer pendant cette session (seules elles déclenchent une extraction).
    @ObservationIgnored private var completedThisSession: Set<String> = []
    @ObservationIgnored private var extracted: Set<String> = []
    /// Relevés en cours, pour ne pas en lancer deux en parallèle sur le même NAS.
    @ObservationIgnored private var refreshing: Set<UUID> = []
    @ObservationIgnored private var lastSnapshot: DownloadsSnapshot?
    @ObservationIgnored private var lastWidgetReload = Date.distantPast
    @ObservationIgnored private var recentlySent: Set<String> = []
    @ObservationIgnored private var toastDismissal: Task<Void, Never>?
    @ObservationIgnored var usageSavedAt = Date()
    @ObservationIgnored var usageNeedsSave = false
    /// Liens premium 1fichier déjà obtenus (préparés pendant que la fenêtre d'ajout est ouverte).
    /// Tâches mises en pause par le mode nuit, par NAS (reprises ensuite, et seulement elles).
    @ObservationIgnored var autoPaused: [UUID: Set<String>] = AppModel.loadAutoPaused()
    /// Raison de la pause automatique en cours (« heures creuses », « appel en cours »), pour l'interface.
    var autoPauseReason: String?
    /// « Reprendre maintenant » : mode nuit ignoré jusqu'à cette date.
    @ObservationIgnored var autoPauseOverride: Date?
    @ObservationIgnored var premiumCache: [String: (link: URL, date: Date)] = [:]
    @ObservationIgnored var spaceCache: [UUID: (date: Date, spaces: [FileStationService.ShareSpace])] = [:]

    init() {
        if Self.isDemo {
            settings = DemoEnvironment.settings()
            secrets = DemoEnvironment.secrets()
            demoTransports = DemoEnvironment.transports()
        } else {
            SharedEnvironment.importLegacyFiles()
            let stored = SharedEnvironment.loadSettings()
            settings = stored
            secrets = SharedEnvironment.secrets(synchronized: stored.iCloudSync)
            demoTransports = [:]
        }
        postProcessed = UserDefaults.standard.stringArray(forKey: "postProcessed") ?? []
        if !Self.isDemo { usage = UsageLedger.read(from: SharedEnvironment.containerURL) }
    }

    // MARK: Cycle de vie

    func start() {
        guard refreshLoop == nil else { return }
        NetworkPath.start()
        if !Self.isDemo {
            Notifier.shared.configure()
            importLegacySecrets()
            applyICloudSync(previouslyEnabled: UserDefaults.standard.object(forKey: "iCloudSyncApplied") as? Bool)
        }
        if Self.isDemo, UserDefaults.standard.bool(forKey: "DSLoadDemoCompose") {
            draft = ComposerDraft(
                text: "Regarde ça : https://1fichier.com/?x8k2j4h6g1 et https://1fichier.com/?m3n5b7v9c2\nhttps://example.org/Show.S02E06.1080p.mkv",
                nasID: nil,
                pageTitle: "Forum — Nouveautés"
            )
        }
        drainInbox()
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshAll()
                await self.applyAutoPause()
                self.drainInbox()
                // Relevé rapide seulement quand il y a quelque chose à suivre : sans téléchargement
                // en cours, inutile de solliciter les NAS toutes les 2 s.
                let base = max(1, self.settings.refreshInterval)
                let interval = !self.isInForeground ? 15 : (self.activeItems.isEmpty ? max(base, 6) : base)
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    func stop() {
        refreshLoop?.cancel()
        refreshLoop = nil
        saveUsage(force: true)
    }

    // MARK: Données dérivées

    var nasList: [NASConfiguration] { settings.nasList }

    func configuration(_ id: UUID) -> NASConfiguration? { settings.nasList.first { $0.id == id } }

    func state(_ id: UUID) -> NASState { states[id] ?? NASState() }

    var allItems: [TaskItem] {
        settings.nasList.flatMap { nas in
            state(nas.id).tasks.map { TaskItem(nasID: nas.id, nasName: nas.name, task: $0) }
        }
    }

    /// Tâches affichées selon la sélection, le filtre et la recherche.
    var visibleItems: [TaskItem] {
        var items = allItems
        if case let .nas(id) = selection { items = items.filter { $0.nasID == id } }
        items = items.filter { filter.includes($0.task) }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            items = items.filter {
                $0.task.title.localizedStandardContains(query) || ($0.task.uri?.localizedStandardContains(query) ?? false)
            }
        }
        return items.sorted {
            if $0.task.sortRank != $1.task.sortRank { return $0.task.sortRank < $1.task.sortRank }
            return ($0.task.createdAt ?? .distantPast) > ($1.task.createdAt ?? .distantPast)
        }
    }

    var activeItems: [TaskItem] { allItems.filter { $0.task.status.isActive } }
    var totalSpeed: Int64 { activeItems.reduce(0) { $0 + $1.task.downloadSpeed } }

    func count(for filter: TaskFilter, nasID: UUID? = nil) -> Int {
        allItems.filter { (nasID == nil || $0.nasID == nasID) && filter.includes($0.task) }.count
    }

    // MARK: Connexions

    func connection(for configuration: NASConfiguration) -> NASConnection {
        if let existing = connections[configuration.id] { return existing }
        let demo = demoTransports
        let connection = NASConnection(
            configuration: configuration,
            secrets: secrets,
            deviceName: SharedEnvironment.deviceName,
            transportFactory: { configuration, _ in
                if let transport = demo[configuration.id] { return transport }
                return SharedEnvironment.transport(for: configuration)
            },
            otpProvider: { [weak self] nas, failed in
                guard let self else { return nil }
                return await self.requestOTP(for: nas, previousAttemptFailed: failed)
            }
        )
        connections[configuration.id] = connection
        return connection
    }

    private func dropConnection(_ id: UUID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        Task { await connection.disconnect() }
    }

    /// Connexion explicite (bouton « Se connecter ») : peut afficher la demande de code OTP.
    func connect(_ id: UUID) async {
        states[id, default: NASState()].phase = .connecting
        await refresh(id, interactive: true)
    }

    func refreshAll() async {
        let ids = settings.nasList.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { await self.refresh(id) }
            }
        }
        publishSnapshot()
        PlatformBridge.updateBadge(activeCount: activeItems.count)
    }

    func refresh(_ id: UUID, interactive: Bool = false) async {
        guard let configuration = configuration(id) else { return }
        guard !refreshing.contains(id) || interactive else { return }
        refreshing.insert(id)
        defer { refreshing.remove(id) }
        let current = state(id)
        if !interactive {
            switch current.phase {
            case .needsLogin, .untrustedCertificate:
                return
            case .failed:
                if let retry = current.nextRetry, retry > Date() { return }
            default:
                break
            }
        }
        if !current.isConnected { states[id, default: NASState()].phase = .connecting }

        let connection = connection(for: configuration)
        do {
            // Les relevés automatiques ne demandent jamais de code : seule une action de
            // l'utilisateur (bouton « Se connecter », envoi…) peut afficher la demande.
            let tasks = try await connection.listTasks(interactive: interactive)
            let endpoint = await connection.activeEndpoint
            var updated = state(id)
            updated.phase = .connected(endpoint?.kind ?? .local)
            updated.tasks = tasks
            updated.lastUpdate = Date()
            updated.nextRetry = nil
            states[id] = updated
            handleChanges(in: tasks, on: configuration)
            recordUsage(tasks, nas: configuration.name)

            // Modèle et température : au plus toutes les 5 minutes.
            if (updated.lastInfoUpdate ?? .distantPast).timeIntervalSinceNow < -300 {
                states[id]?.lastInfoUpdate = Date()
                if let info = try? await connection.systemInfo() { states[id]?.info = info }
            }
        } catch {
            apply(error, to: id)
        }
    }

    private func apply(_ error: Error, to id: UUID) {
        var updated = state(id)
        switch error {
        case is CancellationError:
            updated.phase = .needsLogin
        case let TransportError.untrustedCertificate(host, sha256):
            updated.phase = .untrustedCertificate(host: host, sha256: sha256)
        case SynologyError.otpRequired, SynologyError.otpInvalid:
            updated.phase = .needsLogin
        case SynologyError.invalidCredentials, SynologyError.passwordExpired, SynologyError.accountDisabled,
             SynologyError.ipBlocked, SynologyError.permissionDenied:
            // Réessayer ne servirait à rien (et DSM bloque l'adresse après trop d'échecs).
            updated.phase = .needsLogin
            if state(id).phase != .needsLogin, let message = (error as? LocalizedError)?.errorDescription {
                show("\(configuration(id)?.name ?? "NAS") : \(message)", style: .error)
            }
        default:
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            updated.phase = .failed(message)
            updated.nextRetry = Date().addingTimeInterval(30)
        }
        states[id] = updated
    }

    // MARK: OTP

    /// Les demandes de code sont mises en file : avec plusieurs NAS, elles s'affichent
    /// l'une après l'autre au lieu de s'annuler mutuellement.
    func requestOTP(for nas: NASConfiguration, previousAttemptFailed: Bool) async -> String? {
        PlatformBridge.bringToFront()
        return await withCheckedContinuation { continuation in
            otpQueue.append((OTPRequest(nas: nas, previousAttemptFailed: previousAttemptFailed), continuation))
            presentNextOTPRequest()
        }
    }

    func submitOTP(_ code: String?) {
        guard !otpQueue.isEmpty, otpRequest != nil else { return }
        let (_, continuation) = otpQueue.removeFirst()
        otpRequest = nil
        continuation.resume(returning: code)
        presentNextOTPRequest()
    }

    private func presentNextOTPRequest() {
        guard otpRequest == nil, let next = otpQueue.first else { return }
        // Laisser la feuille précédente se fermer avant d'afficher la suivante.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 650_000_000)
            if self.otpRequest == nil, self.otpQueue.first?.0.id == next.0.id { self.otpRequest = next.0 }
        }
    }

    // MARK: Certificats

    func trustCertificate(nasID: UUID, sha256: String) {
        guard let index = settings.nasList.firstIndex(where: { $0.id == nasID }) else { return }
        let fingerprint = CertificateFingerprint.normalize(sha256)
        if !settings.nasList[index].trustedCertificateSHA256.contains(fingerprint) {
            settings.nasList[index].trustedCertificateSHA256.append(fingerprint)
        }
        Task { await connect(nasID) }
    }

    // MARK: Envoi

    /// Envoie des liens (avec rangement automatique si activé). Renvoie `true` si tout est parti ;
    /// sinon les liens non envoyés reviennent dans la fenêtre d'ajout (rien n'est perdu).
    @discardableResult
    func send(_ urls: [URL], nasID: UUID? = nil, destination: String? = nil, fileNames: [URL: String] = [:]) async -> Bool {
        let plans = LinkDispatcher.plan(urls: urls, settings: settings, nasID: nasID, destination: destination, fileNames: fileNames)
        guard !plans.isEmpty else {
            show(settings.nasList.isEmpty ? "Ajoutez d'abord un NAS dans les réglages." : "Aucun lien à envoyer.", style: .error)
            if !urls.isEmpty { restoreDraft(urls, nasID: nasID) }
            return false
        }
        let failed = await send(plans: plans)
        if !failed.isEmpty { restoreDraft(failed, nasID: nasID) }
        return failed.isEmpty
    }

    /// Envoie des envois déjà répartis ; renvoie les liens qui n'ont pas pu partir.
    /// Un délai dépassé n'est pas compté comme un échec : le NAS a pu recevoir la tâche.
    /// Les liens premium 1fichier sont obtenus d'abord (souvent déjà prêts), puis chaque NAS
    /// reçoit ses liens en parallèle.
    func send(plans: [DispatchPlan]) async -> [URL] {
        let count = plans.reduce(0) { $0 + $1.urls.count }
        if count > 0 { show(count == 1 ? "Envoi du lien…" : "Envoi de \(count) liens…", style: .info) }

        let direct = await premiumLinks(for: plans.flatMap(\.urls))
        enum Outcome { case sent(String), uncertain, failed(Error), missing }
        let jobs: [(plan: DispatchPlan, configuration: NASConfiguration?, connection: NASConnection?, links: [String])] = plans.map { plan in
            let configuration = configuration(plan.nasID)
            return (plan, configuration, configuration.map { connection(for: $0) }, plan.urls.map { (direct[$0] ?? $0).absoluteString })
        }
        let outcomes = await withTaskGroup(of: (Int, Outcome).self) { group in
            for (index, job) in jobs.enumerated() {
                group.addTask {
                    guard let configuration = job.configuration, let connection = job.connection else { return (index, .missing) }
                    do {
                        try await connection.add(urls: job.links, destination: job.plan.destination)
                        let folder = job.plan.destination.isEmpty ? "" : " › \(job.plan.destination)"
                        return (index, .sent(configuration.name + folder))
                    } catch TransportError.timedOut {
                        return (index, .uncertain)
                    } catch {
                        return (index, .failed(error))
                    }
                }
            }
            return await group.reduce(into: [Int: Outcome]()) { $0[$1.0] = $1.1 }
        }

        var sent = 0, uncertain = 0
        var targets: [String] = []
        var touched: Set<UUID> = []
        var failed: [URL] = []
        for (index, job) in jobs.enumerated() {
            switch outcomes[index] ?? .missing {
            case let .sent(target):
                sent += job.plan.urls.count
                targets.append(target)
                touched.insert(job.plan.nasID)
                job.plan.urls.forEach { recentlySent.insert($0.absoluteString) }
            case .uncertain:
                uncertain += job.plan.urls.count
                touched.insert(job.plan.nasID)
                job.plan.urls.forEach { recentlySent.insert($0.absoluteString) }
            case let .failed(error):
                failed += job.plan.urls
                if let configuration = job.configuration {
                    apply(error, to: configuration.id)
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    show("\(configuration.name) : \(message)", style: .error)
                }
            case .missing:
                failed += job.plan.urls
            }
        }
        clipboardLinks.removeAll { recentlySent.contains($0.absoluteString) }
        if failed.isEmpty {
            if uncertain > 0 {
                show("Le NAS a tardé à répondre : vérifiez que les \(uncertain) lien(s) sont bien dans la liste.", style: .info)
            } else if sent > 0 {
                let summary = targets.joined(separator: ", ")
                show(sent == 1 ? "Lien envoyé à \(summary)" : "\(sent) liens envoyés à \(summary)", style: .success)
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for id in touched { group.addTask { await self.refresh(id, interactive: true) } }
        }
        publishSnapshot()
        return failed
    }

    /// Avec une clé API 1fichier : liens premium directs (pleine vitesse, sans module dans DSM).
    /// Renvoie, pour chaque lien 1fichier, son lien direct (les liens déjà obtenus sont réutilisés).
    private func premiumLinks(for urls: [URL], report: Bool = true) async -> [URL: URL] {
        let wanted = urls.filter(LinkExtractor.isOneFichier)
        guard settings.oneFichierDirectLinks, !Self.isDemo, !wanted.isEmpty,
              let key = (try? secrets.string(for: .oneFichierAPIKey)) ?? nil, !key.isEmpty else { return [:] }
        var result: [URL: URL] = [:]
        var missing: [URL] = []
        for url in wanted {
            // Un lien premium reste valable quelques minutes : au-delà, on en redemande un.
            if let cached = premiumCache[url.absoluteString], Date().timeIntervalSince(cached.date) < 240 {
                result[url] = cached.link
            } else {
                missing.append(url)
            }
        }
        guard !missing.isEmpty else { return result }
        let resolved = await OneFichierAPI(apiKey: key, transport: URLSessionTransport()).resolveDirectLinks(missing, pause: 0.5)
        for (original, link) in zip(missing, resolved.links) where link != original {
            result[original] = link
            premiumCache[original.absoluteString] = (link, Date())
        }
        if report, !resolved.problems.isEmpty {
            show("1fichier : " + resolved.problems.joined(separator: " ; "), style: .error)
        }
        return result
    }

    /// Prépare les liens premium pendant que la fenêtre d'ajout est ouverte : l'envoi est
    /// ensuite immédiat.
    func preparePremiumLinks(_ urls: [URL]) async {
        _ = await premiumLinks(for: urls, report: false)
    }

    func restoreDraft(_ urls: [URL], nasID: UUID?) {
        let text = urls.map(\.absoluteString).joined(separator: "\n")
        if var existing = draft {
            existing.text += (existing.text.isEmpty ? "" : "\n") + text
            draft = existing
        } else {
            draft = ComposerDraft(text: text, nasID: nasID)
        }
    }

    /// Ouvre la fenêtre d'ajout avec ces liens (ou les envoie directement si l'option est active).
    func receive(_ urls: [URL], nas: String? = nil, destination: String? = nil, pageTitle: String? = nil, immediate: Bool? = nil) {
        guard !urls.isEmpty else { return }
        let target = settings.nas(matching: nas)?.id
        if immediate ?? settings.sendImmediately, !settings.nasList.isEmpty {
            // En cas d'échec, `send` remet les liens dans la fenêtre d'ajout.
            Task { await send(urls, nasID: target, destination: destination) }
            return
        }
        let text = urls.map(\.absoluteString).joined(separator: "\n")
        if var existing = draft {
            existing.text += (existing.text.isEmpty ? "" : "\n") + text
            draft = existing
        } else {
            draft = ComposerDraft(text: text, nasID: target, destination: destination, pageTitle: pageTitle)
        }
        PlatformBridge.bringToFront()
    }

    func compose(text: String = "") {
        draft = ComposerDraft(text: text, nasID: selectedNASID)
    }

    var selectedNASID: UUID? {
        if case let .nas(id) = selection { return id }
        return nil
    }

    // MARK: URL, boîte de réception, presse-papiers

    func handle(url: URL) {
        switch IncomingRequest(url: url) {
        case let .add(urls, nas, destination)?:
            receive(urls, nas: nas, destination: destination)
        case .inbox?:
            drainInbox()
        case nil:
            break
        }
    }

    func drainInbox() {
        let items = SharedEnvironment.inbox.drain()
        guard !items.isEmpty else { return }
        let urls = items.flatMap(\.urls)
        receive(urls, pageTitle: items.count == 1 ? items[0].pageTitle : nil)
    }

    /// Appelé quand le presse-papiers change (macOS) ou quand l'app revient au premier plan.
    func clipboardDidChange(_ text: String?) {
        guard settings.watchClipboard, let text else { return }
        let links = LinkExtractor.links(in: text).filter { !recentlySent.contains($0.absoluteString) }
        clipboardLinks = links
        // DSLoad en arrière-plan : une notification propose d'envoyer le lien sans ouvrir l'app.
        let downloads = links.filter(LinkExtractor.isLikelyDownload)
        if settings.notifyCopiedLinks, !downloads.isEmpty, !PlatformBridge.isFrontmost, !Self.isDemo {
            Notifier.shared.notifyCopied(downloads, defaultNAS: settings.defaultNAS?.name)
        }
    }

    /// Bouton « Envoyer » de la notification d'un lien copié.
    func sendFromNotification(_ urls: [URL], choose: Bool) {
        if choose {
            receive(urls, immediate: false)
        } else {
            Task { await send(urls) }
        }
    }

    func sendClipboardLinks() {
        let links = clipboardLinks
        clipboardLinks = []
        receive(links)
    }

    // MARK: Actions sur les tâches

    func perform(_ action: DownloadStationService.Action, on items: [TaskItem]) async {
        let grouped = Dictionary(grouping: items, by: \.nasID)
        for (nasID, items) in grouped {
            guard let configuration = configuration(nasID) else { continue }
            do {
                try await connection(for: configuration).perform(action, ids: items.map(\.task.id))
            } catch {
                show((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, style: .error)
            }
            await refresh(nasID)
        }
    }

    func pauseAll() async { await perform(.pause, on: allItems.filter { $0.task.status.canPause }) }
    func resumeAll() async { await perform(.resume, on: allItems.filter { $0.task.status.canResume }) }
    func clearCompleted() async { await perform(.delete, on: allItems.filter { $0.task.status.isComplete }) }

    // MARK: Post-traitement : rangement et extraction

    private func handleChanges(in tasks: [DownloadTask], on configuration: NASConfiguration) {
        var detector = detectors[configuration.id] ?? TaskChangeDetector()
        let events = detector.update(with: tasks)
        detectors[configuration.id] = detector

        for event in events {
            switch event {
            case let .completed(task):
                let key = "\(configuration.id.uuidString)/\(task.id)"
                // Une seule fois par tâche, même si deux relevés se chevauchent.
                guard !postProcessed.contains(key) else { continue }
                postProcessed.append(key)
                if postProcessed.count > 500 { postProcessed.removeFirst(postProcessed.count - 500) }
                UserDefaults.standard.set(postProcessed, forKey: "postProcessed")
                completedThisSession.insert(key)

                if settings.notifyOnCompletion, !Self.isDemo {
                    let canExtract = !settings.autoExtract && ExtractionService.isExtractableArchive(task.title)
                    Notifier.shared.notifyCompleted(task: task, nas: configuration, offerExtraction: canExtract)
                }
                relocateIfNeeded(task, on: configuration, tasks: tasks)
            case let .failed(task):
                if settings.notifyOnCompletion, !Self.isDemo { Notifier.shared.notifyFailed(task: task, nas: configuration) }
            case .added:
                break
            }
        }
        if settings.autoExtract { extractCompletedArchives(in: tasks, on: configuration) }
    }

    /// Rangement selon les règles (fichiers isolés ; les archives découpées restent ensemble).
    private func relocateIfNeeded(_ task: DownloadTask, on configuration: NASConfiguration, tasks: [DownloadTask]) {
        if let base = ExtractionService.multipartBaseName(task.title),
           tasks.filter({ ExtractionService.multipartBaseName($0.title) == base && $0.destination == task.destination }).count > 1 {
            return
        }
        guard let folder = LinkDispatcher.relocation(for: task, on: configuration, settings: settings) else { return }
        let key = "\(configuration.id.uuidString)/\(task.id)"
        Task {
            do {
                let moved = try await connection(for: configuration).relocate(task: task, to: folder)
                show("« \(task.title) » rangé dans \(folder)", style: .info)
                // Archive isolée rangée : on l'extrait à son nouvel emplacement.
                if settings.autoExtract, ExtractionService.isExtractableArchive(moved.title), extracted.insert(key).inserted {
                    await extract(TaskItem(nasID: configuration.id, nasName: configuration.name, task: moved))
                }
            } catch {
                show("Rangement impossible : \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)", style: .error)
            }
        }
    }

    /// Extrait les archives dont toutes les parties sont téléchargées, si l'une d'elles
    /// s'est terminée pendant cette session (on n'extrait pas d'anciennes archives au lancement).
    private func extractCompletedArchives(in tasks: [DownloadTask], on configuration: NASConfiguration) {
        for task in tasks where task.status.isComplete && ExtractionService.isExtractableArchive(task.title) {
            let key = "\(configuration.id.uuidString)/\(task.id)"
            guard !extracted.contains(key), ExtractionService.allPartsFinished(of: task, among: tasks) else { continue }
            let base = ExtractionService.multipartBaseName(task.title)
            let set = base == nil ? [task] : tasks.filter { ExtractionService.multipartBaseName($0.title) == base }
            let finishedNow = set.contains { completedThisSession.contains("\(configuration.id.uuidString)/\($0.id)") }
            guard finishedNow else { continue }
            // Une archive isolée qui sera rangée est extraite après son déplacement.
            if base == nil, LinkDispatcher.relocation(for: task, on: configuration, settings: settings) != nil { continue }
            extracted.insert(key)
            Task { await extract(TaskItem(nasID: configuration.id, nasName: configuration.name, task: task)) }
        }
    }

    var archivePasswords: [String] {
        let raw = (try? secrets.string(for: .archivePasswords)) ?? nil
        return (raw ?? "").split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Extrait l'archive sur le NAS et suit la progression.
    func extract(_ item: TaskItem) async {
        guard let configuration = configuration(item.nasID) else { return }
        let connection = connection(for: configuration)
        extractions[item.id] = 0
        defer { extractions[item.id] = nil }
        do {
            let job = try await connection.extract(task: item.task, passwords: archivePasswords, createSubfolder: settings.extractToSubfolder)
            var finished = false
            for _ in 0..<3600 {
                let status = try await connection.extractionStatus(taskID: job)
                extractions[item.id] = status.progress
                if status.finished {
                    finished = true
                    break
                }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard finished else { throw SynologyError.operationTimedOut }
            show("« \(item.task.title) » extrait sur \(configuration.name)", style: .success)
            if settings.notifyOnCompletion { Notifier.shared.notifyExtracted(title: item.task.title, nas: configuration) }
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            show("Extraction de « \(item.task.title) » : \(message)", style: .error)
        }
    }

    func extractFromNotification(nasID: UUID, taskID: String) {
        guard let configuration = configuration(nasID),
              let task = state(nasID).tasks.first(where: { $0.id == taskID }) else { return }
        extracted.insert("\(nasID.uuidString)/\(task.id)")
        Task { await extract(TaskItem(nasID: nasID, nasName: configuration.name, task: task)) }
    }

    // MARK: Gestion des NAS

    func save(nas configuration: NASConfiguration, password: String?, totpSeed: String?) {
        do {
            if let password, !password.isEmpty { try secrets.set(password, for: .password(nas: configuration.id)) }
            var configuration = configuration
            if let totpSeed {
                let trimmed = totpSeed.trimmingCharacters(in: .whitespacesAndNewlines)
                try secrets.set(trimmed.isEmpty ? nil : trimmed, for: .totpSecret(nas: configuration.id))
                configuration.generatesOTP = !trimmed.isEmpty
            }
            if let index = settings.nasList.firstIndex(where: { $0.id == configuration.id }) {
                settings.nasList[index] = configuration
            } else {
                settings.nasList.append(configuration)
                if settings.defaultNASID == nil { settings.defaultNASID = configuration.id }
            }
            states[configuration.id] = NASState()
            Task { await connect(configuration.id) }
        } catch {
            show("Trousseau : \(error.localizedDescription)", style: .error)
        }
    }

    func remove(nas id: UUID) {
        try? secrets.removeAll(nas: id)
        settings.nasList.removeAll { $0.id == id }
        if settings.defaultNASID == id { settings.defaultNASID = settings.nasList.first?.id }
        if selection == .nas(id) { selection = .all }
    }

    /// Oublie le jeton d'appareil : le prochain accès redemandera un code OTP.
    func forgetDevice(nas id: UUID) {
        try? secrets.set(nil, for: .deviceToken(nas: id))
        dropConnection(id)
        states[id] = NASState(phase: .needsLogin)
    }

    func hasPassword(nas id: UUID) -> Bool {
        ((try? secrets.string(for: .password(nas: id))) ?? nil)?.isEmpty == false
    }

    func hasDeviceToken(nas id: UUID) -> Bool {
        ((try? secrets.string(for: .deviceToken(nas: id))) ?? nil)?.isEmpty == false
    }

    /// Diagnostic pas à pas (adresses, certificat, API, compte, Download Station), sans OTP.
    func diagnose(nas id: UUID) async -> [DiagnosticStep] {
        guard let configuration = configuration(id) else { return [] }
        let demo = demoTransports
        let connection = NASConnection(
            configuration: configuration,
            secrets: secrets,
            deviceName: SharedEnvironment.deviceName,
            transportFactory: { configuration, _ in
                if let transport = demo[configuration.id] { return transport }
                return SharedEnvironment.transport(for: configuration)
            },
            otpProvider: { _, _ in nil }
        )
        return await connection.diagnose()
    }

    /// Parcours des dossiers pour choisir la destination.
    func folders(nas id: UUID, in path: String?) async throws -> [FileStationService.Folder] {
        guard let configuration = configuration(id) else { return [] }
        let connection = connection(for: configuration)
        if let path { return try await connection.subfolders(of: path) }
        return try await connection.sharedFolders()
    }

    /// Infos 1fichier (nom, taille) si une clé API est enregistrée.
    func oneFichierInfo(for url: URL) async -> Result<OneFichierAPI.FileInfo, Error>? {
        guard !Self.isDemo, LinkExtractor.isOneFichier(url),
              let key = (try? secrets.string(for: .oneFichierAPIKey)) ?? nil, !key.isEmpty else { return nil }
        let api = OneFichierAPI(apiKey: key, transport: URLSessionTransport())
        do {
            return .success(try await api.info(for: url))
        } catch {
            return .failure(error)
        }
    }

    // MARK: Réglages

    private func settingsDidChange(from old: AppSettings) {
        do {
            if !Self.isDemo { try SharedEnvironment.saveSettings(settings) }
        } catch {
            show("Impossible d'enregistrer les réglages : \(error.localizedDescription)", style: .error)
        }
        if !Self.isDemo {
            if settings.iCloudSync != old.iCloudSync { applyICloudSync(previouslyEnabled: old.iCloudSync) }
            if settings.iCloudSync, !applyingRemoteSettings { cloud.localDidChange(settings) }
        }
        let newByID = Dictionary(uniqueKeysWithValues: settings.nasList.map { ($0.id, $0) })
        for previous in old.nasList where newByID[previous.id] != previous {
            dropConnection(previous.id)
            if newByID[previous.id] == nil {
                states[previous.id] = nil
                detectors[previous.id] = nil
            }
        }
        if settings.watchClipboard == false { clipboardLinks = [] }
    }

    // MARK: iCloud

    /// Mots de passe, codes et jetons d'appareil de la version non signée → Trousseau partagé.
    private func importLegacySecrets() {
        #if os(macOS)
        // À chaque lancement : sans effet une fois les secrets repris (seuls les secrets
        // absents du nouveau Trousseau sont cherchés dans l'ancien).
        guard SharedEnvironment.hasAppGroupEntitlement, !settings.nasList.isEmpty else { return }
        let count = SharedEnvironment.secrets(synchronized: settings.iCloudSync)
            .importLegacy(SecretKey.all(for: settings.nasList.map(\.id)) + settings.nasList.map { SecretKey.deviceToken(nas: $0.id) })
        if count > 0 { show("Identifiants de l'ancienne version repris (\(count)).", style: .success) }
        #endif
    }

    /// Active ou coupe la synchronisation : réglages via iCloud, secrets via le Trousseau iCloud
    /// (les secrets existants sont réécrits dans le bon mode ; le jeton d'appareil reste local).
    private func applyICloudSync(previouslyEnabled: Bool?) {
        let enabled = settings.iCloudSync
        let store = SharedEnvironment.secrets(synchronized: enabled)
        if previouslyEnabled != enabled {
            store.migrate(SecretKey.all(for: settings.nasList.map(\.id)))
            UserDefaults.standard.set(enabled, forKey: "iCloudSyncApplied")
        }
        secrets = store
        for id in Array(connections.keys) { dropConnection(id) }

        if enabled {
            cloud.start(current: settings) { [weak self] remote in
                self?.applyRemoteSettings(remote)
            }
        } else {
            cloud.stop()
        }
    }

    /// Retour au premier plan : récupère les réglages modifiés entre-temps sur un autre appareil
    /// (iOS ne prévient pas une app suspendue).
    func reconcileICloud() {
        guard settings.iCloudSync, !Self.isDemo else { return }
        cloud.start(current: settings) { [weak self] remote in
            self?.applyRemoteSettings(remote)
        }
    }

    /// Dernière version des réglages dans iCloud : appareil et date (écran Réglages).
    var iCloudSnapshot: CloudSettingsEnvelope? { settings.iCloudSync && !Self.isDemo ? cloud.remote : nil }

    /// « Envoyer à mes autres appareils » : publie tout de suite les réglages de cet appareil.
    func pushSettingsToICloud() {
        guard settings.iCloudSync, !settings.nasList.isEmpty else { return }
        cloud.localDidChange(settings)
        show("Réglages envoyés à vos autres appareils.", style: .success)
    }

    /// Réglages modifiés sur un autre appareil (nouveau NAS, règle…).
    private func applyRemoteSettings(_ remote: AppSettings) {
        guard remote != settings else { return }
        applyingRemoteSettings = true
        settings = remote
        applyingRemoteSettings = false
        show("Réglages mis à jour depuis un autre appareil", style: .info)
        Task { await refreshAll() }
    }

    // MARK: Messages et widgets

    func show(_ message: String, style: Toast.Style) {
        let toast = Toast(message: message, style: style)
        self.toast = toast
        toastDismissal?.cancel()
        toastDismissal = Task { [weak self] in
            try? await Task.sleep(nanoseconds: style == .error ? 6_000_000_000 : 3_500_000_000)
            guard !Task.isCancelled else { return }
            if self?.toast?.id == toast.id { self?.toast = nil }
        }
    }

    private func publishSnapshot() {
        let entries = settings.nasList.map { (nasName: $0.name, tasks: state($0.id).tasks) }
        let status = settings.nasList.map { nas -> DownloadsSnapshot.NASStatus in
            let state = state(nas.id)
            var message: String?
            switch state.phase {
            case .needsLogin: message = "Connexion requise"
            case .untrustedCertificate: message = "Certificat à approuver"
            case let .failed(text): message = text
            default: break
            }
            return DownloadsSnapshot.NASStatus(name: nas.name, model: state.info?.model, isReachable: state.isConnected,
                                               message: message, needsLogin: state.phase == .needsLogin)
        }
        let snapshot = DownloadsSnapshot.make(from: entries, nasStatus: status)
        guard !Self.isDemo else { return }
        defer { lastSnapshot = snapshot }
        try? snapshot.write(to: SharedEnvironment.containerURL)

        // Recharger les widgets quand la liste change, ou au plus toutes les 15 s.
        let previous = lastSnapshot
        let structureChanged = previous?.items.map(\.id) != snapshot.items.map(\.id)
            || previous?.items.map(\.status) != snapshot.items.map(\.status)
        if structureChanged || Date().timeIntervalSince(lastWidgetReload) > 15 {
            lastWidgetReload = Date()
            #if canImport(WidgetKit)
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        }
        LiveActivityController.shared.update(with: snapshot)
    }
}
