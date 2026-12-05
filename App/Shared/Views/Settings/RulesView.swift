import DSLoadKit
import SwiftUI

/// Règles de rangement automatique.
struct RulesView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: RoutingRule?

    var body: some View {
        @Bindable var model = model

        Form {
            Section {
                Toggle("Ranger automatiquement les téléchargements", isOn: $model.settings.rulesEnabled)
            } footer: {
                Text("Chaque lien part dans le dossier de la première règle qui correspond. Pour 1fichier, dont les liens ne contiennent pas le nom du fichier, la règle est appliquée une fois le fichier téléchargé : DSLoad le déplace alors sur le NAS.")
            }

            Section("Règles (la première qui correspond l'emporte)") {
                ForEach($model.settings.rules) { $rule in
                    HStack {
                        Toggle(isOn: $rule.isEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rule.name)
                                Text(summary(for: rule))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        Button {
                            editing = rule
                        } label: {
                            Image(systemName: "pencil.circle")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Modifier")
                    }
                }
                .onMove { model.settings.rules.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { model.settings.rules.remove(atOffsets: $0) }

                Button {
                    editing = RoutingRule(name: "Nouvelle règle", conditions: [.fileExtension(["mkv"])], destination: "")
                } label: {
                    Label("Ajouter une règle", systemImage: "plus")
                }
            }
            .disabled(!model.settings.rulesEnabled)
        }
        .formStyle(.grouped)
        .navigationTitle("Rangement")
        .sheet(item: $editing) { rule in
            RuleEditorView(rule: rule) { updated in
                if let index = model.settings.rules.firstIndex(where: { $0.id == updated.id }) {
                    model.settings.rules[index] = updated
                } else {
                    model.settings.rules.append(updated)
                }
            }
            .environment(model)
        }
    }

    private func summary(for rule: RoutingRule) -> String {
        let conditions = rule.conditions.map(\.summary).joined(separator: " et ")
        let nas = rule.nasID.flatMap(model.configuration)?.name ?? "NAS par défaut"
        let folder = rule.destination.isEmpty ? "dossier par défaut" : rule.destination
        return "\(conditions) → \(nas) › \(folder)"
    }
}

/// Édition d'une règle : conditions, NAS, dossier.
struct RuleEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var rule: RoutingRule
    var onSave: (RoutingRule) -> Void

    @State private var showingFolderPicker = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Nom", text: $rule.name)
                }
                Section {
                    ForEach(rule.conditions.indices, id: \.self) { index in
                        ConditionRow(condition: $rule.conditions[index])
                    }
                    .onDelete { rule.conditions.remove(atOffsets: $0) }
                    Button {
                        rule.conditions.append(.keyword(""))
                    } label: {
                        Label("Ajouter une condition", systemImage: "plus")
                    }
                } header: {
                    Text("Si…")
                } footer: {
                    Text("Toutes les conditions doivent être remplies.")
                }
                Section("Alors envoyer vers") {
                    Picker("NAS", selection: $rule.nasID) {
                        Text("NAS par défaut").tag(UUID?.none)
                        ForEach(model.nasList) { nas in Text(nas.name).tag(Optional(nas.id)) }
                    }
                    HStack {
                        TextField("Dossier", text: $rule.destination, prompt: Text("video/Films"))
                            .autocorrectionDisabled()
                        Button {
                            showingFolderPicker = true
                        } label: {
                            Image(systemName: "folder")
                        }
                        .disabled(targetNAS == nil)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Règle")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annuler") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        rule.destination = NASConfiguration.normalizeDestination(rule.destination)
                        onSave(rule)
                        dismiss()
                    }
                    .disabled(rule.name.isEmpty || rule.conditions.isEmpty)
                }
            }
            .sheet(isPresented: $showingFolderPicker) {
                if let nas = targetNAS {
                    FolderPickerView(nas: nas) { rule.destination = $0 }
                        .environment(model)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
    }

    private var targetNAS: NASConfiguration? {
        rule.nasID.flatMap(model.configuration) ?? model.settings.defaultNAS
    }
}

private struct ConditionRow: View {
    @Binding var condition: RoutingRule.Condition

    private enum Kind: String, CaseIterable, Identifiable {
        case fileExtension, keyword, host, tvEpisode, pattern
        var id: String { rawValue }
        var title: String {
            switch self {
            case .fileExtension: "Extension"
            case .keyword: "Contient"
            case .host: "Site"
            case .tvEpisode: "Épisode de série"
            case .pattern: "Expression régulière"
            }
        }
    }

    private var kind: Binding<Kind> {
        Binding {
            switch condition {
            case .fileExtension: .fileExtension
            case .keyword: .keyword
            case .host: .host
            case .tvEpisode: .tvEpisode
            case .pattern: .pattern
            }
        } set: { newKind in
            let text = value.wrappedValue
            switch newKind {
            case .fileExtension: condition = .fileExtension(Self.extensions(from: text))
            case .keyword: condition = .keyword(text)
            case .host: condition = .host(text)
            case .tvEpisode: condition = .tvEpisode
            case .pattern: condition = .pattern(text)
            }
        }
    }

    private var value: Binding<String> {
        Binding {
            switch condition {
            case let .fileExtension(list): list.joined(separator: ", ")
            case let .keyword(text), let .host(text), let .pattern(text): text
            case .tvEpisode: ""
            }
        } set: { text in
            switch condition {
            case .fileExtension: condition = .fileExtension(Self.extensions(from: text))
            case .keyword: condition = .keyword(text)
            case .host: condition = .host(text)
            case .pattern: condition = .pattern(text)
            case .tvEpisode: break
            }
        }
    }

    var body: some View {
        HStack {
            Picker("", selection: kind) {
                ForEach(Kind.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            if case .tvEpisode = condition {
                Text("S01E02, 1x02…").foregroundStyle(.secondary)
            } else {
                TextField("Valeur", text: value, prompt: Text(placeholder))
                    .autocorrectionDisabled()
            }
        }
    }

    private var placeholder: String {
        switch condition {
        case .fileExtension: "mkv, mp4"
        case .keyword: "1080p"
        case .host: "1fichier"
        case .pattern: #"^Linux.*\.iso$"#
        case .tvEpisode: ""
        }
    }

    private static func extensions(from text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == ";" })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) }
            .filter { !$0.isEmpty }
    }
}
