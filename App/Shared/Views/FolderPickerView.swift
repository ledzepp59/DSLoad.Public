import DSLoadKit
import SwiftUI

/// Navigation dans les dossiers partagés du NAS pour choisir la destination.
struct FolderPickerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var nas: NASConfiguration
    var onPick: (String) -> Void

    @State private var path: [FileStationService.Folder] = []

    var body: some View {
        NavigationStack(path: $path) {
            FolderList(nas: nas, folder: nil, onPick: pick)
                .navigationDestination(for: FileStationService.Folder.self) { folder in
                    FolderList(nas: nas, folder: folder, onPick: pick)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annuler") { dismiss() }
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
    }

    private func pick(_ folder: FileStationService.Folder) {
        onPick(folder.destination)
        dismiss()
    }
}

private struct FolderList: View {
    @Environment(AppModel.self) private var model
    var nas: NASConfiguration
    var folder: FileStationService.Folder?
    var onPick: (FileStationService.Folder) -> Void

    @State private var folders: [FileStationService.Folder] = []
    @State private var error: String?
    @State private var isLoading = true

    var body: some View {
        List {
            if let folder {
                Section {
                    Button {
                        onPick(folder)
                    } label: {
                        Label("Choisir « \(folder.name) »", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                    }
                }
            }
            Section {
                ForEach(folders) { child in
                    NavigationLink(value: child) {
                        Label(child.name, systemImage: folder == nil ? "externaldrive" : "folder")
                    }
                }
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if let error {
                ContentUnavailableView("Dossiers indisponibles", systemImage: "folder.badge.questionmark", description: Text(error))
            } else if folders.isEmpty && folder == nil {
                ContentUnavailableView("Aucun dossier partagé", systemImage: "folder")
            }
        }
        .navigationTitle(folder?.name ?? nas.name)
        .task {
            do {
                folders = try await model.folders(nas: nas.id, in: folder?.path)
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isLoading = false
        }
    }
}
