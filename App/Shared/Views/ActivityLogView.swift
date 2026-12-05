import DSLoadKit
import SwiftUI

/// Journal technique : chaque échange avec les NAS (réponses brutes de DSM, secrets masqués).
/// « Copier tout » produit un texte à transmettre pour analyser un problème.
struct ActivityLogView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [ActivityLog.Entry] = []
    @State private var onlyErrors = false
    @State private var hideRefreshes = true
    @State private var copied = false

    private var visible: [ActivityLog.Entry] {
        entries.reversed().filter { entry in
            (!onlyErrors || !entry.succeeded) && (!hideRefreshes || !(entry.method == "list" && entry.succeeded) || entry.api.contains("FileStation"))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Erreurs seulement", isOn: $onlyErrors)
                    Toggle("Masquer les actualisations réussies", isOn: $hideRefreshes)
                }
                Section("\(visible.count) échange(s)") {
                    ForEach(visible) { entry in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Requête").font(.caption.weight(.semibold))
                                Text(entry.request.isEmpty ? "—" : entry.request)
                                Text("Réponse").font(.caption.weight(.semibold))
                                Text(entry.response.isEmpty ? "—" : entry.response)
                            }
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(.vertical, 4)
                        } label: {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(entry.succeeded ? .green : .red)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(entry.api.replacingOccurrences(of: "SYNO.", with: "")).\(entry.method)")
                                        .font(.callout.weight(.medium))
                                    Text("\(entry.date.formatted(date: .omitted, time: .standard)) · \(entry.host) · \(Int(entry.duration * 1000)) ms")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if !entry.succeeded {
                                        Text(entry.outcome).font(.caption).foregroundStyle(.red)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Journal technique")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        PlatformBridge.copy(ActivityLog.shared.export(skipRefreshes: hideRefreshes))
                        copied = true
                    } label: {
                        Label(copied ? "Copié" : "Copier tout", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                }
                ToolbarItem {
                    Button("Effacer", systemImage: "trash") {
                        ActivityLog.shared.clear()
                        entries = []
                    }
                }
            }
            .task {
                while !Task.isCancelled {
                    entries = ActivityLog.shared.all
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 520)
        #endif
    }
}
