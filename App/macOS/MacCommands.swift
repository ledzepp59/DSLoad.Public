import AppKit
import DSLoadKit
import SwiftUI

/// Menus de l'app : Fichier › Nouveau téléchargement, Coller les liens, Actualiser…
struct DSLoadCommands: Commands {
    var model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Nouveau téléchargement…") { model.compose() }
                .keyboardShortcut("n", modifiers: .command)
            Button("Coller les liens") {
                let links = LinkExtractor.links(in: PlatformBridge.clipboardString ?? "")
                if links.isEmpty {
                    model.show("Aucun lien dans le presse-papiers.", style: .info)
                } else {
                    model.receive(links, immediate: false)
                }
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
        }
        CommandMenu("Téléchargements") {
            Button("Actualiser") { Task { await model.refreshAll() } }
                .keyboardShortcut("r", modifiers: .command)
            Divider()
            Button("Tout mettre en pause") { Task { await model.pauseAll() } }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button("Tout reprendre") { Task { await model.resumeAll() } }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Retirer les tâches terminées") { Task { await model.clearCompleted() } }
            Divider()
            Picker("Afficher", selection: Binding(get: { model.filter }, set: { model.filter = $0 })) {
                ForEach(TaskFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
        }
    }
}

/// Icône de la barre des menus : flèche animée pendant les téléchargements.
struct MenuBarLabel: View {
    var model: AppModel

    var body: some View {
        let active = model.activeItems.count
        if active > 0 {
            Label("\(active)", systemImage: "arrow.down.circle.fill")
                .labelStyle(.titleAndIcon)
        } else {
            Image(systemName: "arrow.down.circle")
        }
    }
}

/// Fenêtre de la barre des menus : coup d'œil sur les téléchargements et envoi rapide.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("DSLoad").font(.headline)
                Spacer()
                if !model.activeItems.isEmpty {
                    Text(Formatting.speed(model.totalSpeed))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
            }

            if !model.clipboardLinks.isEmpty {
                Button {
                    model.sendClipboardLinks()
                    openMain()
                } label: {
                    Label(model.clipboardLinks.count == 1 ? "Envoyer le lien copié" : "Envoyer les \(model.clipboardLinks.count) liens copiés",
                          systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            let items = Array(model.activeItems.prefix(6))
            if items.isEmpty {
                Text(model.nasList.isEmpty ? "Aucun NAS configuré." : "Aucun téléchargement en cours.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 10) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.task.title).lineLimit(1).truncationMode(.middle).font(.callout)
                            if let progress = item.task.progress {
                                ProgressView(value: progress).controlSize(.small)
                            } else {
                                ProgressView().progressViewStyle(.linear).controlSize(.small)
                            }
                            Text(caption(for: item)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button("Nouveau…") {
                    model.compose()
                    openMain()
                }
                Button("Ouvrir DSLoad") { openMain() }
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .help("Réglages")
                Button {
                    NSApp.terminate(nil)
                } label: {
                    Image(systemName: "power")
                }
                .help("Quitter DSLoad")
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(width: 320)
    }

    private func caption(for item: TaskItem) -> String {
        var parts = [item.nasName]
        if let progress = item.task.progress { parts.append(Formatting.percent(progress)) }
        if item.task.downloadSpeed > 0 { parts.append(Formatting.speed(item.task.downloadSpeed)) }
        if let remaining = item.task.estimatedTimeRemaining { parts.append(Formatting.duration(remaining)) }
        return parts.joined(separator: " · ")
    }

    private func openMain() {
        openWindow(id: "main")
        NSApp.activate()
    }
}
