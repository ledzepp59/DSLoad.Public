import Charts
import DSLoadKit
import SwiftUI

/// Récapitulatif des données téléchargées par les NAS : totaux, graphique par jour,
/// répartition par NAS et par source (1fichier, torrent, hébergeurs…).
struct UsageView: View {
    @Environment(AppModel.self) private var model
    @State private var period: Period = .month
    @State private var confirmingReset = false

    enum Period: String, CaseIterable, Identifiable {
        case week, month, year
        var id: String { rawValue }
        var title: String {
            switch self {
            case .week: "7 jours"
            case .month: "30 jours"
            case .year: "12 mois"
            }
        }
        var days: Int {
            switch self {
            case .week: 7
            case .month: 30
            case .year: 365
            }
        }
    }

    private var calendar: Calendar { .current }
    private var entries: [UsageLedger.Entry] { model.usage.entries(calendar: calendar) }

    private var periodStart: Date {
        calendar.date(byAdding: .day, value: -(period.days - 1), to: calendar.startOfDay(for: Date())) ?? Date()
    }

    private var periodEntries: [UsageLedger.Entry] { entries.filter { $0.day >= periodStart } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                totals
                chartCard
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 16, alignment: .top)], spacing: 16) {
                    breakdown(title: "Par NAS", symbol: "externaldrive", groups: grouped(\.nas))
                    breakdown(title: "Par source", symbol: "link", groups: grouped(\.source))
                }
                footer
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Consommation")
        .toolbar {
            ToolbarItem {
                Picker("Période", selection: $period) {
                    ForEach(Period.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        .confirmationDialog("Remettre les compteurs à zéro ?", isPresented: $confirmingReset) {
            Button("Remettre à zéro", role: .destructive) { model.resetUsage() }
        } message: {
            Text("L'historique de consommation de cet appareil sera effacé. Les téléchargements ne sont pas touchés.")
        }
    }

    // MARK: Totaux

    private var totals: some View {
        let today = calendar.startOfDay(for: Date())
        let month = calendar.date(from: calendar.dateComponents([.year, .month], from: Date())) ?? today
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            TotalCard(title: "Aujourd'hui", bytes: model.usage.total(since: today), symbol: "sun.max.fill", tint: .orange)
            TotalCard(title: "7 derniers jours", bytes: model.usage.total(since: week), symbol: "calendar", tint: .blue)
            TotalCard(title: month.formatted(.dateTime.month(.wide)).capitalized, bytes: model.usage.total(since: month), symbol: "calendar.badge.clock", tint: .purple)
            TotalCard(title: "Au total", bytes: model.usage.total, symbol: "sum", tint: .green)
        }
    }

    // MARK: Graphique

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(period == .year ? "Par mois" : "Par jour").font(.headline)
                Spacer()
                Text(Formatting.bytes(periodEntries.reduce(0) { $0 + $1.bytes }))
                    .font(.headline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if periodEntries.isEmpty {
                ContentUnavailableView("Rien sur cette période", systemImage: "chart.bar",
                                       description: Text("Les données apparaissent au fil des téléchargements."))
                    .frame(height: 200)
            } else {
                Chart(periodEntries, id: \.self) { entry in
                    BarMark(
                        x: .value("Date", entry.day, unit: period == .year ? .month : .day),
                        y: .value("Données", Double(entry.bytes) / 1_000_000_000)
                    )
                    .foregroundStyle(by: .value("NAS", entry.nas))
                    .cornerRadius(3)
                }
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine()
                        AxisValueLabel { if let gb = value.as(Double.self) { Text(Formatting.bytes(Int64(gb * 1_000_000_000))) } }
                    }
                }
                .chartXScale(domain: periodStart...Date())
                .frame(height: 220)
            }
        }
        .padding(16)
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }

    // MARK: Répartition

    private func grouped(_ key: KeyPath<UsageLedger.Entry, String>) -> [(name: String, bytes: Int64)] {
        Dictionary(grouping: periodEntries, by: { $0[keyPath: key] })
            .map { ($0.key, $0.value.reduce(0) { $0 + $1.bytes }) }
            .sorted { $0.1 > $1.1 }
    }

    private func breakdown(title: String, symbol: String, groups: [(name: String, bytes: Int64)]) -> some View {
        let maximum = max(1, groups.first?.bytes ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.headline)
            if groups.isEmpty {
                Text("—").foregroundStyle(.secondary)
            }
            ForEach(groups, id: \.name) { group in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(group.name).lineLimit(1)
                        Spacer()
                        Text(Formatting.bytes(group.bytes)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    GeometryReader { proxy in
                        Capsule()
                            .fill(.tint.opacity(0.85))
                            .frame(width: max(4, proxy.size.width * Double(group.bytes) / Double(maximum)))
                    }
                    .frame(height: 6)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 16))
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(footerText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Remettre à zéro…") { confirmingReset = true }
                .controlSize(.small)
        }
    }

    private var footerText: String {
        let since = model.usage.since.map { " depuis le \($0.formatted(date: .long, time: .omitted))" } ?? ""
        return "Données reçues par les NAS\(since), relevées par DSLoad sur cet appareil. Les tâches déjà présentes dans Download Station sont comptées au jour de leur création ; un téléchargement terminé puis supprimé pendant que DSLoad était fermé n'est pas compté."
    }
}

private struct TotalCard: View {
    var title: String
    var bytes: Int64
    var symbol: String
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.subheadline)
                .foregroundStyle(tint)
            Text(Formatting.bytes(bytes))
                .font(.title.weight(.semibold))
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .animation(.default, value: bytes)
    }
}
