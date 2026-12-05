import DSLoadKit
import SwiftUI

/// Réglages : fenêtre à onglets sur macOS, liste navigable sur iOS.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        #if os(macOS)
        TabView {
            Tab("Général", systemImage: "gearshape") { GeneralSettings() }
            Tab("NAS", systemImage: "externaldrive") { NASListSettings() }
            Tab("Rangement", systemImage: "folder.badge.gearshape") { RulesView() }
            Tab("Archives", systemImage: "doc.zipper") { ArchiveSettings() }
            Tab("1fichier", systemImage: "1.circle") { OneFichierSettings() }
            Tab("Aide", systemImage: "questionmark.circle") { HelpView() }
        }
        .frame(width: 620, height: 520)
        #else
        List {
            Section {
                NavigationLink { NASListSettings() } label: { Label("NAS", systemImage: "externaldrive") }
                NavigationLink { RulesView() } label: { Label("Rangement automatique", systemImage: "folder.badge.gearshape") }
                NavigationLink { ArchiveSettings() } label: { Label("Archives", systemImage: "doc.zipper") }
                NavigationLink { OneFichierSettings() } label: { Label("1fichier", systemImage: "1.circle") }
            }
            Section {
                NavigationLink { GeneralSettings() } label: { Label("Général", systemImage: "gearshape") }
                NavigationLink { HelpView() } label: { Label("Aide", systemImage: "questionmark.circle") }
            }
        }
        .navigationTitle("Réglages")
        #endif
    }
}

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Envoi") {
                Toggle("Envoyer sans confirmation les liens reçus de Safari et du menu Partager", isOn: $model.settings.sendImmediately)
                Toggle("Proposer les liens copiés dans le presse-papiers", isOn: $model.settings.watchClipboard)
                #if os(macOS)
                Toggle("Notification quand un lien de téléchargement est copié (DSLoad en arrière-plan)", isOn: $model.settings.notifyCopiedLinks)
                    .disabled(!model.settings.watchClipboard)
                #endif
                Picker("NAS par défaut", selection: $model.settings.defaultNASID) {
                    ForEach(model.nasList) { nas in Text(nas.name).tag(Optional(nas.id)) }
                }
                .disabled(model.nasList.isEmpty)
            }
            Section {
                Toggle("Synchroniser via iCloud", isOn: $model.settings.iCloudSync)
                if model.settings.iCloudSync {
                    if let snapshot = model.iCloudSnapshot {
                        LabeledContent("Dernière synchronisation") {
                            Text("\(snapshot.device), \(snapshot.modifiedAt.formatted(.relative(presentation: .named)))")
                                .foregroundStyle(.secondary)
                        }
                        LabeledContent("NAS dans iCloud", value: snapshot.settings.nasList.map(\.name).joined(separator: ", "))
                    } else {
                        Label("Rien dans iCloud pour l'instant (ou iCloud indisponible sur cet appareil).", systemImage: "icloud.slash")
                            .foregroundStyle(.secondary)
                    }
                    Button("Envoyer ces réglages à mes autres appareils", systemImage: "icloud.and.arrow.up") {
                        model.pushSettingsToICloud()
                    }
                    .disabled(model.nasList.isEmpty)
                }
            } header: {
                Text("iCloud")
            } footer: {
                Text("Vos NAS, adresses, règles et options sont partagés entre votre Mac, votre iPhone et votre iPad. Les mots de passe et clés passent par le Trousseau iCloud (chiffré de bout en bout par Apple). Seul le jeton d'appareil DSM reste propre à chaque appareil : sur un nouvel appareil, le code OTP est demandé une seule fois. Nécessite le Trousseau iCloud activé (Réglages → [votre nom] → iCloud → Mots de passe et trousseau).")
            }
            QuietHoursSection(quiet: $model.settings.quietHours, reason: model.autoPauseReason)
            Section("Suivi") {
                Toggle("Notifier à la fin des téléchargements", isOn: $model.settings.notifyOnCompletion)
                Picker("Actualisation", selection: $model.settings.refreshInterval) {
                    Text("Toutes les secondes").tag(1.0)
                    Text("Toutes les 2 secondes").tag(2.0)
                    Text("Toutes les 5 secondes").tag(5.0)
                    Text("Toutes les 10 secondes").tag(10.0)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Général")
    }
}

/// Mode nuit : plage horaire de pause et pause pendant les appels.
private struct QuietHoursSection: View {
    @Binding var quiet: QuietHours
    var reason: String?

    var body: some View {
        Section {
            Toggle("Mettre en pause les téléchargements la nuit", isOn: $quiet.enabled)
            if quiet.enabled {
                DatePicker("De", selection: time(\.start), displayedComponents: .hourAndMinute)
                DatePicker("À", selection: time(\.end), displayedComponents: .hourAndMinute)
            }
            #if os(macOS)
            Toggle("Mettre en pause pendant les appels vidéo (caméra utilisée)", isOn: $quiet.pauseDuringCalls)
            #else
            Toggle("Mettre en pause pendant les appels", isOn: $quiet.pauseDuringCalls)
            #endif
            if let reason {
                Label(reason + " : téléchargements en pause", systemImage: "moon.zzz.fill")
                    .foregroundStyle(.indigo)
            }
        } header: {
            Text("Mode nuit")
        } footer: {
            Text("DSLoad met en pause les téléchargements en cours, puis reprend seulement ceux qu'il a suspendus (jamais ceux que vous avez mis en pause vous-même). Un lien envoyé pendant ce temps attend la fin de la plage. Fonctionne tant que DSLoad est ouvert, par exemple dans la barre des menus du Mac.")
        }
    }

    /// Minutes depuis minuit ↔ date du jour, pour le sélecteur d'heure.
    private func time(_ keyPath: WritableKeyPath<QuietHours, Int>) -> Binding<Date> {
        Binding {
            Calendar.current.date(bySettingHour: quiet[keyPath: keyPath] / 60, minute: quiet[keyPath: keyPath] % 60, second: 0, of: Date()) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            quiet[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }
}

struct NASListSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: NASConfiguration?

    var body: some View {
        Form {
            Section {
                ForEach(model.nasList) { nas in
                    Button {
                        editing = nas
                    } label: {
                        HStack {
                            NASRow(nas: nas, state: model.state(nas.id))
                            Spacer()
                            if model.hasDeviceToken(nas: nas.id) {
                                Label("Appareil approuvé", systemImage: "checkmark.seal.fill")
                                    .labelStyle(.iconOnly)
                                    .foregroundStyle(.green)
                                    .help("Appareil approuvé par DSM : le code OTP n'est plus demandé.")
                            }
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    editing = NASConfiguration.blank
                } label: {
                    Label("Ajouter un NAS…", systemImage: "plus")
                }
            } footer: {
                Text("Chaque NAS a son adresse locale et son accès distant ; DSLoad choisit automatiquement.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("NAS")
        .sheet(item: $editing) { nas in
            NASEditorView(original: nas)
                .environment(model)
        }
    }
}

struct ArchiveSettings: View {
    @Environment(AppModel.self) private var model
    @State private var passwords = ""
    @State private var loaded = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                Toggle("Extraire automatiquement les archives téléchargées", isOn: $model.settings.autoExtract)
                Toggle("Extraire dans un sous-dossier portant le nom de l'archive", isOn: $model.settings.extractToSubfolder)
            } footer: {
                Text("L'extraction (ZIP, RAR y compris multi-parties, 7z, tar…) est faite par le NAS lui-même via File Station, dès que DSLoad voit le téléchargement se terminer. Une notification permet aussi d'extraire en un clic. Pour une extraction même quand DSLoad est fermé, activez aussi dans DSM : Download Station → Paramètres → Extraction automatique.")
            }
            Section {
                TextEditor(text: $passwords)
                    .font(.system(.body, design: .monospaced))
                    .frame(minHeight: 90)
                    .onChange(of: passwords) { _, value in
                        guard loaded else { return }
                        try? model.secrets.set(value.isEmpty ? nil : value, for: .archivePasswords)
                    }
            } header: {
                Text("Mots de passe à essayer")
            } footer: {
                Text("Un par ligne. DSLoad essaie d'abord sans mot de passe, puis chacun d'eux. Stockés dans le Trousseau.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Archives")
        .onAppear {
            passwords = ((try? model.secrets.string(for: .archivePasswords)) ?? nil) ?? ""
            loaded = true
        }
    }
}

struct OneFichierSettings: View {
    @Environment(AppModel.self) private var model
    @State private var apiKey = ""
    @State private var hasKey = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if hasKey {
                    LabeledContent("Clé API") {
                        HStack {
                            Label("Enregistrée", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                            Button("Supprimer", role: .destructive) {
                                try? model.secrets.set(nil, for: .oneFichierAPIKey)
                                hasKey = false
                            }
                        }
                    }
                } else {
                    SecureField("Clé API", text: $apiKey)
                    Button("Enregistrer") {
                        try? model.secrets.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .oneFichierAPIKey)
                        apiKey = ""
                        hasKey = true
                    }
                    .disabled(apiKey.isEmpty)
                }
            } header: {
                Text("Compte premium")
            } footer: {
                Text("La clé API se trouve sur 1fichier.com → Mon compte → Paramètres → API. Elle reste dans le Trousseau, et se révoque à tout moment depuis votre compte 1fichier. Votre mot de passe 1fichier n'est pas nécessaire.")
            }

            Section {
                Toggle("Envoyer des liens premium directs", isOn: $model.settings.oneFichierDirectLinks)
                    .disabled(!hasKey)
            } footer: {
                Text("DSLoad demande à 1fichier un lien de téléchargement premium et l'envoie au NAS : Download Station télécharge à pleine vitesse, sans module 1fichier ni compte à configurer dans DSM. En cas d'échec (fichier supprimé, clé refusée), le lien d'origine est envoyé et la raison s'affiche.")
            }

            Section {
                Label("Autre possibilité, sans clé API : renseigner votre identifiant et votre mot de passe 1fichier dans DSM → Download Station → Paramètres → Hébergement de fichiers → 1fichier.", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("1fichier")
        .onAppear {
            hasKey = (((try? model.secrets.string(for: .oneFichierAPIKey)) ?? nil)?.isEmpty == false)
        }
    }
}

struct HelpView: View {
    var body: some View {
        Form {
            Section("Envoyer des liens") {
                HelpRow(symbol: "safari", title: "Depuis Safari", text: "Activez l'extension DSLoad (Safari → Réglages → Extensions). Le bouton de la barre d'outils liste les liens 1fichier de la page ; un clic droit sur un lien propose « Envoyer vers DSLoad ».")
                HelpRow(symbol: "square.and.arrow.up", title: "Menu Partager", text: "« DSLoad » apparaît dans le menu Partager de toutes les apps.")
                HelpRow(symbol: "doc.on.clipboard", title: "Presse-papiers", text: "Copiez un lien : DSLoad propose de l'envoyer. ⇧⌘V colle directement les liens.")
                HelpRow(symbol: "hand.draw", title: "Glisser-déposer", text: "Déposez des liens ou du texte sur la fenêtre de DSLoad.")
                HelpRow(symbol: "wand.and.stars", title: "Raccourcis et Siri", text: "« Envoyer vers DSLoad » est disponible dans l'app Raccourcis.")
                HelpRow(symbol: "link", title: "Schéma d'URL", text: "dsload://add?url=…&nas=Bureau depuis un script ou un autre outil.")
            }
            Section("Sécurité") {
                HelpRow(symbol: "key.fill", title: "Trousseau", text: "Mots de passe, jetons d'appareil DSM et clés sont dans le Trousseau de l'appareil, jamais ailleurs.")
                HelpRow(symbol: "checkmark.shield", title: "Certificats", text: "Un certificat auto-signé n'est accepté que si vous approuvez son empreinte précise.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Aide")
    }
}

private struct HelpRow: View {
    var symbol: String
    var title: String
    var text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
