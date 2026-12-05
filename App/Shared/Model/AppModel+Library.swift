import DSLoadKit
import Foundation

/// Ce que DSLoad sait d'un lien avant l'envoi : nom, taille, doublons déjà présents.
struct LinkAnalysis: Equatable {
    var fileName: String?
    var size: Int64?
    var duplicates: [DuplicateMatch] = []
    /// Les NAS ont été interrogés (sinon : analyse en cours).
    var isComplete = false

    var blockingDuplicate: DuplicateMatch? { duplicates.first(where: \.isBlocking) }
}

/// Espace libre du dossier partagé visé par un envoi, comparé à la taille connue des fichiers.
struct SpaceCheck: Identifiable, Equatable {
    var nasID: UUID
    var nasName: String
    var share: String
    /// Dossier deviné à partir des téléchargements précédents (destination laissée vide).
    var isGuessed: Bool
    var free: Int64
    var total: Int64
    var needed: Int64

    var id: String { "\(nasID)|\(share)" }
    /// On garde une marge de 1 Go : un volume plein bloque aussi DSM.
    var isInsufficient: Bool { needed > 0 && needed + 1_000_000_000 > free }
    var isTight: Bool { !isInsufficient && total > 0 && Double(free - needed) / Double(total) < 0.05 }
}

extension AppModel {
    // MARK: Consommation

    func recordUsage(_ tasks: [DownloadTask], nas: String) {
        guard usage.record(tasks: tasks, nas: nas) else { return }
        usageNeedsSave = true
        saveUsage(force: false)
    }

    func saveUsage(force: Bool) {
        guard !Self.isDemo, usageNeedsSave, force || Date().timeIntervalSince(usageSavedAt) > 60 else { return }
        usageNeedsSave = false
        usageSavedAt = Date()
        try? usage.write(to: SharedEnvironment.containerURL)
    }

    func resetUsage() {
        usage = UsageLedger()
        // Les tâches actuelles ne doivent pas être recomptées au prochain relevé.
        for nas in nasList { usage.record(tasks: state(nas.id).tasks, nas: nas.name) }
        usage = usage.withoutHistory()
        usageNeedsSave = true
        saveUsage(force: true)
    }

    // MARK: Analyse avant envoi

    /// Nom et taille d'un lien : API 1fichier (avec clé), sinon en-têtes HTTP.
    func identify(_ link: URL) async -> (name: String?, size: Int64?, isDead: Bool) {
        if LinkExtractor.isOneFichier(link) {
            switch await oneFichierInfo(for: link) {
            case let .success(info)?: return (info.filename, info.size, false)
            case let .failure(error)?:
                if case OneFichierAPI.InfoError.notFound = error { return (nil, nil, true) }
                return (nil, nil, false)
            case nil: return (nil, nil, false)
            }
        }
        if link.scheme?.lowercased() == "magnet" {
            let items = URLComponents(string: link.absoluteString)?.queryItems
            return (items?.first { $0.name == "dn" }?.value, items?.first { $0.name == "xl" }?.value.flatMap { Int64($0) }, false)
        }
        guard !Self.isDemo, let result = await LinkProbe.probe(link, transport: URLSessionTransport()) else {
            return (LinkProbe.fallback(link)?.fileName, nil, false)
        }
        return (result.fileName, result.size, false)
    }

    /// Cherche ce fichier (ou une autre version du même film / épisode) dans Download Station
    /// et dans les dossiers des NAS connectés.
    func findDuplicates(of fileName: String) async -> [DuplicateMatch] {
        typealias Candidate = (nasName: String, name: String, location: DuplicateMatch.Location, size: Int64?)
        var candidates: [Candidate] = allItems.map { ($0.nasName, $0.task.title, .task(status: $0.task.status), $0.task.size > 0 ? $0.task.size : nil) }

        if let pattern = DuplicateFinder.searchPattern(for: fileName), !Self.isDemo {
            let targets = nasList.filter { state($0.id).isConnected }.map { ($0, connection(for: $0)) }
            var folders: [UUID: [String]] = [:]
            for (nas, _) in targets { folders[nas.id] = await searchFolders(for: nas) }
            let found = await withTaskGroup(of: [Candidate].self) { group in
                for (nas, connection) in targets {
                    let paths = folders[nas.id] ?? []
                    group.addTask {
                        let files = (try? await connection.search(pattern: pattern, in: paths, interactive: false)) ?? []
                        return files.map { (nas.name, $0.name, .file(path: $0.path), $0.size) }
                    }
                }
                return await group.reduce(into: [Candidate]()) { $0 += $1 }
            }
            candidates += found
        }
        return DuplicateFinder.matches(for: fileName, among: candidates)
    }

    /// Dossiers partagés où chercher : ceux des destinations habituelles du NAS (réglages,
    /// règles, téléchargements récents), sinon tous ceux qui contiennent des médias.
    private func searchFolders(for nas: NASConfiguration) async -> [String] {
        var shares: [String] = []
        func add(_ destination: String?) {
            guard let share = Self.share(of: destination), !shares.contains(share) else { return }
            shares.append(share)
        }
        add(nas.defaultDestination)
        for rule in settings.rules where rule.nasID == nil || rule.nasID == nas.id { add(rule.destination) }
        for task in state(nas.id).tasks { add(task.destination) }
        if !shares.isEmpty { return shares.map { "/" + $0 } }
        let ignored: Set<String> = ["homes", "home", "web", "web_packages", "docker", "surveillance", "netbackup", "activebackupforbusiness"]
        return await spaces(for: nas).map(\.name).filter { !ignored.contains($0.lowercased()) }.map { "/" + $0 }
    }

    // MARK: Espace libre

    /// Espace des dossiers partagés d'un NAS connecté (mis en cache une minute).
    func spaces(for nas: NASConfiguration) async -> [FileStationService.ShareSpace] {
        if let cached = spaceCache[nas.id], Date().timeIntervalSince(cached.date) < 60 { return cached.spaces }
        guard !Self.isDemo, state(nas.id).isConnected,
              let spaces = try? await connection(for: nas).shareSpaces(interactive: false) else { return spaceCache[nas.id]?.spaces ?? [] }
        spaceCache[nas.id] = (Date(), spaces)
        return spaces
    }

    /// Espace libre pour chaque envoi prévu, à partir de la taille connue des fichiers.
    func spaceChecks(for plans: [DispatchPlan], sizes: [URL: Int64]) async -> [SpaceCheck] {
        var checks: [SpaceCheck] = []
        for plan in plans {
            guard let nas = configuration(plan.nasID) else { continue }
            let explicit = Self.share(of: plan.destination)
            guard let share = explicit ?? usualShare(of: nas),
                  let space = await spaces(for: nas).first(where: { $0.name.caseInsensitiveCompare(share) == .orderedSame }) else { continue }
            let needed = plan.urls.reduce(Int64(0)) { $0 + (sizes[$1] ?? 0) }
            if let index = checks.firstIndex(where: { $0.nasID == nas.id && $0.share == space.name }) {
                checks[index].needed += needed
            } else {
                checks.append(SpaceCheck(nasID: nas.id, nasName: nas.name, share: space.name, isGuessed: explicit == nil,
                                         free: space.free, total: space.total, needed: needed))
            }
        }
        return checks
    }

    /// Autre NAS dont le dossier habituel a la place, pour une suggestion.
    func alternative(for check: SpaceCheck) async -> (nas: NASConfiguration, free: Int64)? {
        var best: (NASConfiguration, Int64)?
        for nas in nasList where nas.id != check.nasID && state(nas.id).isConnected {
            guard let share = Self.share(of: nas.defaultDestination) ?? usualShare(of: nas),
                  let space = await spaces(for: nas).first(where: { $0.name.caseInsensitiveCompare(share) == .orderedSame }),
                  space.free > check.needed + 1_000_000_000, space.free > (best?.1 ?? 0) else { continue }
            best = (nas, space.free)
        }
        return best
    }

    /// Dossier partagé le plus utilisé par les téléchargements du NAS (destination « par défaut »).
    private func usualShare(of nas: NASConfiguration) -> String? {
        if let share = Self.share(of: nas.defaultDestination) { return share }
        let shares = state(nas.id).tasks.compactMap { Self.share(of: $0.destination) }
        return Dictionary(grouping: shares, by: { $0 }).max { $0.value.count < $1.value.count }?.key
    }

    /// « nas3/Films » → « nas3 ».
    static func share(of destination: String?) -> String? {
        guard let destination else { return nil }
        let first = NASConfiguration.normalizeDestination(destination).split(separator: "/").first.map(String.init)
        return first?.isEmpty == false ? first : nil
    }
}

// MARK: - Mode nuit

extension AppModel {
    /// Met en pause les téléchargements pendant la plage horaire choisie ou un appel, puis
    /// reprend ceux que DSLoad a suspendus (jamais ceux mis en pause à la main).
    func applyAutoPause() async {
        guard !Self.isDemo else { return }
        let quiet = settings.quietHours
        let reason: String?
        if let override = autoPauseOverride, override > Date() {
            reason = nil
        } else if quiet.isActive(at: Date()) {
            reason = "Mode nuit jusqu'à \(quiet.endLabel)"
        } else if quiet.pauseDuringCalls, CallMonitor.isInCall {
            reason = "Appel en cours"
        } else {
            reason = nil
        }
        autoPauseReason = reason

        var pausedCount = 0, resumedCount = 0
        for nas in nasList where state(nas.id).isConnected {
            let plan = AutoPause.plan(tasks: state(nas.id).tasks, paused: autoPaused[nas.id] ?? [], shouldPause: reason != nil)
            let connection = connection(for: nas)
            if !plan.pause.isEmpty, (try? await connection.perform(.pause, ids: plan.pause, interactive: false)) != nil {
                pausedCount += plan.pause.count
            }
            if !plan.resume.isEmpty, (try? await connection.perform(.resume, ids: plan.resume, interactive: false)) != nil {
                resumedCount += plan.resume.count
            }
            autoPaused[nas.id] = plan.paused.isEmpty ? nil : plan.paused
        }
        saveAutoPaused()

        if let reason, pausedCount > 0 {
            show("\(reason) : \(pausedCount == 1 ? "téléchargement mis" : "\(pausedCount) téléchargements mis") en pause.", style: .info)
        } else if reason == nil, resumedCount > 0 {
            show(resumedCount == 1 ? "Téléchargement repris." : "\(resumedCount) téléchargements repris.", style: .success)
        }
        if pausedCount + resumedCount > 0 {
            for nas in nasList where state(nas.id).isConnected { await refresh(nas.id) }
        }
    }

    /// Reprend tout de suite les téléchargements, jusqu'à la fin de la plage en cours (ou une heure
    /// pendant un appel), sans désactiver le mode nuit.
    func overrideAutoPause() {
        let quiet = settings.quietHours
        autoPauseOverride = quiet.isActive(at: Date()) ? quiet.nextEnd(after: Date()) : Date().addingTimeInterval(3600)
        Task { await applyAutoPause() }
    }

    static func loadAutoPaused() -> [UUID: Set<String>] {
        let raw = UserDefaults.standard.dictionary(forKey: "autoPaused") as? [String: [String]] ?? [:]
        return Dictionary(uniqueKeysWithValues: raw.compactMap { key, value in UUID(uuidString: key).map { ($0, Set(value)) } })
    }

    func saveAutoPaused() {
        let raw = Dictionary(uniqueKeysWithValues: autoPaused.map { ($0.key.uuidString, Array($0.value)) })
        UserDefaults.standard.set(raw, forKey: "autoPaused")
    }
}
