import DSLoadKit
import SwiftUI

/// Ligne d'un téléchargement : icône du type de fichier, nom, progression, débit, temps restant.
struct TaskRow: View {
    @Environment(AppModel.self) private var model
    var item: TaskItem
    /// Progression d'une extraction en cours sur le NAS, le cas échéant.
    var extraction: Double?

    private var task: DownloadTask { item.task }

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: task.symbolName)
                .font(.title3)
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottomTrailing) {
                    if LinkExtractor.isOneFichier(URL(string: task.uri ?? "") ?? URL(string: "about:blank")!) {
                        Text("1f")
                            .font(.system(size: 8, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(Color.red, in: Capsule())
                            .offset(x: 4, y: 4)
                            .accessibilityLabel("1fichier")
                    }
                }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(task.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    if isCompact, extraction == nil, task.status == .downloading, let progress = task.progress {
                        // Sur iPhone, le pourcentage remplace l'étiquette (plus de place pour le nom).
                        Text(Formatting.percent(progress))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                            .contentTransition(.numericText())
                    } else {
                        StatusBadge(status: task.status, extracting: extraction != nil)
                    }
                }

                if let extraction {
                    ProgressView(value: extraction)
                        .tint(.indigo)
                } else if task.status.isActive || task.status == .paused, task.downloaded > 0 || task.status == .downloading,
                          let progress = task.progress {
                    ProgressView(value: progress)
                        .tint(tint)
                        .animation(.smooth, value: progress)
                } else if task.status == .downloading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(tint)
                }

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(task.status == .error ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var tint: Color {
        switch task.status {
        case .downloading, .finishing, .extracting, .hashChecking: .accentColor
        case .waiting, .fileHostingWaiting, .preprocessing: .teal
        case .paused: .orange
        case .finished, .seeding: .green
        case .error, .captchaNeeded: .red
        case .unknown: .gray
        }
    }

    private var detail: String {
        var parts: [String] = []
        if (model.selection == .all || model.selection == nil) && model.nasList.count > 1 { parts.append(item.nasName) }

        if let extraction {
            parts.append("Extraction sur le NAS · \(Formatting.percent(extraction))")
            return parts.joined(separator: " · ")
        }

        // Les serveurs de 1fichier mettent environ une minute à livrer le premier octet :
        // le dire, plutôt que de laisser croire que rien ne se passe.
        if task.downloaded == 0, [.waiting, .preprocessing, .downloading].contains(task.status),
           let uri = task.uri.flatMap(URL.init(string:)), LinkExtractor.isOneFichier(uri) {
            let elapsed = task.createdAt.map { Int(Date().timeIntervalSince($0)) }.flatMap { $0 >= 0 ? $0 : nil }
            parts.append("1fichier prépare le fichier" + (elapsed.map { " · \($0) s (≈ 1 min)" } ?? " (≈ 1 min)"))
            return parts.joined(separator: " · ")
        }

        switch task.status {
        case .downloading, .finishing, .waiting, .paused, .fileHostingWaiting, .preprocessing, .hashChecking, .extracting:
            if task.downloaded == 0, task.status != .downloading {
                parts.append(task.status == .paused ? "En pause" : "En file d'attente")
                if task.size > 0 { parts.append(Formatting.bytes(task.size)) }
            } else if task.size > 0 {
                parts.append("\(Formatting.bytes(task.downloaded)) / \(Formatting.bytes(task.size))")
                if !isCompact, let progress = task.progress { parts.append(Formatting.percent(progress)) }
            }
            if task.status == .downloading, task.downloadSpeed > 0 { parts.append(Formatting.speed(task.downloadSpeed)) }
            if let remaining = task.estimatedTimeRemaining {
                parts.append(isCompact ? Formatting.duration(remaining) : "\(Formatting.duration(remaining)) restantes")
            }
            if task.status == .fileHostingWaiting { parts.append("l'hébergeur impose une attente") }
        case .finished, .seeding:
            if task.size > 0 { parts.append(Formatting.bytes(task.size)) }
            if let destination = task.destination, !destination.isEmpty { parts.append("› \(destination)") }
        case .error:
            parts.append(task.statusDetail.map(Notifier.describe) ?? "Erreur")
        case .captchaNeeded:
            parts.append("Captcha à résoudre dans Download Station")
        case .unknown:
            break
        }
        return parts.joined(separator: " · ")
    }
}

struct StatusBadge: View {
    var status: DownloadTask.Status
    var extracting = false

    var body: some View {
        Text(extracting ? "Extraction" : status.localizedName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var color: Color {
        if extracting { return .indigo }
        switch status {
        case .downloading, .finishing, .extracting, .hashChecking: return .accentColor
        case .waiting, .fileHostingWaiting, .preprocessing: return .teal
        case .paused: return .orange
        case .finished, .seeding: return .green
        case .error, .captchaNeeded: return .red
        case .unknown: return .gray
        }
    }
}
