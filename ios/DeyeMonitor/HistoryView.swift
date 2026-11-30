import SwiftUI

/// Tab 2 — patterns over time.
struct HistoryView: View {
    @ObservedObject var store: Store

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Історія").font(.display(34, .bold)).padding(.top, 8)
                if let stats = store.response?.data {
                    StatsCard(rows: stats.daily ?? stats.daily30 ?? [])
                    if let acc = stats.schedule30 {
                        ScheduleAccuracyCard(acc: acc)
                    }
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
                        OutageCalendar(days: stats.daily30 ?? [], version: charts.version).equatable()
                        HeatmapCard(rows: stats.heatmap28 ?? [], version: charts.version).equatable()
                        ChargeChart(model: charts).equatable()
                        LoadChart(model: charts).equatable()
                        DailyChart(model: charts).equatable()
                    }
                    OutageList(outages: stats.outages ?? [])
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
}
