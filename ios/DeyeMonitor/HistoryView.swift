import SwiftUI

/// Tab 2 — patterns over time.
struct HistoryView: View {
    @ObservedObject var store: Store
    @AppStorage("historyMore") private var more = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Історія").font(.display(34, .bold)).padding(.top, 8)
                if let stats = store.response?.data {
                    StatsCard(rows: stats.daily ?? stats.daily30 ?? [], typical: stats.insights?.hourlyW, tariff: stats.energy30?.tariff)
                    OutageList(outages: stats.outages ?? [])
                    if let acc = stats.schedule30 {
                        ScheduleAccuracyCard(acc: acc)
                    }
                    if let charts = store.charts {
                        HeatmapCard(rows: stats.heatmap28 ?? [], version: charts.version).equatable()
                    }
                    moreToggle
                    if more {
                        // the deeper cuts: kept, but out of the way
                        if let peaks = stats.peaks30, peaks.maxW != nil {
                            PeaksCard(peaks: peaks, sampleS: store.response?.live?.sampleS)
                        }
                        if let ins = stats.insights, ins.weekKwh != nil {
                            ConsumptionCard(insights: ins, tariff: stats.energy30?.tariff)
                        }
                        if !(stats.appliances ?? []).isEmpty || !(store.response?.appliances?.devices ?? []).isEmpty {
                            AppliancesCard(live: store.response?.appliances, stats: stats.appliances ?? [],
                                           tariff: stats.energy30?.tariff)
                        }
                        if let charts = store.charts {
                            ChargeChart(model: charts).equatable()
                            LoadChart(model: charts).equatable()
                            OutageCalendar(days: stats.daily30 ?? [], version: charts.version).equatable()
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .refreshable { await store.refresh() }
    }

    private var moreToggle: some View {
        Button { withAnimation(.snappy) { more.toggle() } } label: {
            HStack {
                Text(more ? "Менше" : "Більше: піки, споживання, прилади, графіки за 7 днів")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Image(systemName: "chevron.down").rotationEffect(.degrees(more ? 180 : 0))
            }
            .foregroundStyle(Theme.series)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
