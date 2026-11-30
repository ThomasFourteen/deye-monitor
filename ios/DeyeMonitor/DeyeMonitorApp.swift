import Combine
import SwiftUI
import WidgetKit

@main
struct DeyeMonitorApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.locale, Fmt.uk)
        }
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var response: DashboardResponse?
    @Published var charts: ChartModel?
    @Published var error: String?
    private var lastWidgetReload = Date.distantPast
    private var lastGridOn: Bool?
    private var lastScheduleKey: String?

    func refresh() async {
        do {
            let r = try await APIClient.shared.fetch()
            let version = r.generatedAt ?? 0
            // heavy chart prep only when the 5-minute statistics actually changed
            if let stats = r.data, charts?.version != version {
                charts = await Task.detached(priority: .userInitiated) { ChartModel(stats: stats, version: version) }.value
            }
            response = r
            error = nil
            LiveActivityManager.sync(with: r.live, schedule: r.schedule)
            let grid = r.live?.gridOn
            // a new or changed YASNO schedule reaches the widgets at once, not at their next timeline
            let scheduleKey = r.schedule.map { s in
                [s.today, s.tomorrow].map { d in d.map { "\($0.date)|\($0.status)|\($0.intervals.map(\.start))|\($0.intervals.map(\.end))" } ?? "-" }
                    .joined(separator: "/")
            }
            if grid != lastGridOn || scheduleKey != lastScheduleKey || Date.now.timeIntervalSince(lastWidgetReload) > 600 {
                WidgetCenter.shared.reloadAllTimelines()
                lastWidgetReload = .now
                lastGridOn = grid
                lastScheduleKey = scheduleKey
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ContentView: View {
    @StateObject private var store = Store()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let state = PowerState(store.response?.live)
        TabView {
            NowView(store: store)
                .background(AmbientBackground(state: state))
                .tabItem { Label("Зараз", systemImage: "bolt.fill") }
            HistoryView(store: store)
                .background(AmbientBackground(state: state))
                .tabItem { Label("Історія", systemImage: "chart.xyaxis.line") }
            SystemView(store: store)
                .background(AmbientBackground(state: state))
                .tabItem { Label("Система", systemImage: "gauge.with.dots.needle.67percent") }
        }
        .tint(state.accent)
        .sensoryFeedback(.impact(weight: .medium), trigger: store.response?.live?.gridOn)
        .task {
            LiveActivityManager.demoIfRequested()
            // refresh every 30 s while the screen is up; the task is cancelled with the view
            while !Task.isCancelled {
                await store.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
        .onChange(of: phase) { _, new in if new == .active { Task { await store.refresh() } } }
    }
}
