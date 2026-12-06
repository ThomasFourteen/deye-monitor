import Charts
import SwiftUI

/// Statistics for a day, a week or a month: switch with the segments, pinch to zoom, swipe to step back,
/// tap a bar for its value and double-tap a day to open it.
struct StatsCard: View {
    let rows: [DayRow]
    var typical: [Double?]? = nil
    var tariff: Double? = nil

    enum Scale: Int, CaseIterable, Identifiable {
        case day, week, month
        var id: Int { rawValue }
        var title: String { ["День", "Тиждень", "Місяць"][rawValue] }
        var component: Calendar.Component { [.day, .weekOfYear, .month][rawValue] }
        var previous: String { ["вчора", "мин. тижня", "мин. місяця"][rawValue] }
    }

    enum Metric: Int, CaseIterable, Identifiable {
        case off, load, grid, battery
        var id: Int { rawValue }
        var title: String { ["Без світла", "Спожито", "З мережі", "Батарея"][rawValue] }
        var symbol: String { ["bolt.slash.fill", "house.fill", "powerplug.fill", "battery.50percent"][rawValue] }
        /// Is less better? (colours the comparison with the previous period)
        var lowerIsBetter: Bool { self != .battery }
    }

    @State private var scale: Scale = .week
    @State private var anchor: Date = Fmt.kyivCalendar.startOfDay(for: .now)
    @State private var metric: Metric = .off
    @State private var picked: Date?
    @State private var details: [String: DayDetail] = [:]
    @State private var dayStatus: String?
    @State private var showDetail = false

    private let cal = Fmt.kyivCalendar
    private var today: Date { cal.startOfDay(for: .now) }
    private var byDate: [String: DayRow] { Dictionary(rows.map { ($0.date, $0) }, uniquingKeysWith: { $1 }) }
    private var earliest: Date {
        (rows.first(where: { $0.hasData == true }) ?? rows.first).map(\.day) ?? today
    }

    // MARK: periods

    private func period(_ a: Date) -> DateInterval {
        cal.dateInterval(of: scale.component, for: a) ?? DateInterval(start: a, duration: 86400)
    }
    private var current: DateInterval { period(anchor) }
    private func step(_ n: Int) -> Date? {
        guard let d = cal.date(byAdding: scale.component, value: n, to: anchor) else { return nil }
        let p = period(d)
        return p.start > today || p.end <= earliest ? nil : d
    }

    private var title: String {
        let p = current
        switch scale {
        case .day:
            if p.start == today { return "Сьогодні" }
            if cal.date(byAdding: .day, value: 1, to: p.start) == today { return "Вчора" }
            return Self.df("EEEE, d MMMM").string(from: p.start)
        case .week:
            let last = p.end.addingTimeInterval(-1)
            let sameMonth = cal.isDate(p.start, equalTo: last, toGranularity: .month)
            let a = Self.df(sameMonth ? "d" : "d MMM").string(from: p.start)
            return "\(a) – \(Self.df("d MMM").string(from: last))"
        case .month:
            let s = Self.df("LLLL yyyy").string(from: p.start)
            return s.prefix(1).uppercased() + s.dropFirst()
        }
    }

    private static var formatters: [String: DateFormatter] = [:]
    static func df(_ format: String) -> DateFormatter {
        if let f = formatters[format] { return f }
        let f = DateFormatter()
        f.locale = Fmt.uk
        f.timeZone = Fmt.kyiv
        f.dateFormat = format
        formatters[format] = f
        return f
    }

    // MARK: numbers

    private struct Bar: Identifiable {
        let date: Date
        let value: Double?   // nil: no data (or the future)
        var id: Date { date }
    }

    private struct Totals {
        var offMin = 0.0, outages = 0, longestMin = 0.0
        var load: Double?, grid: Double?, socMin: Double?
        var days = 0
        func value(_ m: Metric) -> Double? {
            switch m {
            case .off: return days > 0 ? offMin / 60 : nil
            case .load: return load
            case .grid: return grid
            case .battery: return socMin
            }
        }
    }

    /// Totals of a period; `days` limits it to its first N days (to compare a week in progress fairly).
    private func totals(_ whole: DateInterval, days limit: Int? = nil) -> Totals {
        var t = Totals()
        var d = whole.start
        let p = limit.flatMap { cal.date(byAdding: .day, value: $0, to: whole.start) }
            .map { DateInterval(start: whole.start, end: min($0, whole.end)) } ?? whole
        let map = byDate
        while d < p.end, d <= today {
            if let r = map[Fmt.isoDay.string(from: d)], r.hasData == true {
                t.days += 1
                t.offMin += r.offMin ?? 0
                t.outages += r.outages ?? 0
                t.longestMin = max(t.longestMin, r.longestMin ?? 0)
                if let v = r.loadKwh { t.load = (t.load ?? 0) + v }
                if let v = r.importKwh { t.grid = (t.grid ?? 0) + v }
                if let v = r.socMin { t.socMin = min(t.socMin ?? 100, v) }
            }
            guard let n = cal.date(byAdding: .day, value: 1, to: d) else { break }
            d = n
        }
        return t
    }

    private var bars: [Bar] {
        let p = current
        if scale == .day { return hourBars(p) }
        var out: [Bar] = []
        var d = p.start
        let map = byDate
        while d < p.end {
            let r = map[Fmt.isoDay.string(from: d)]
            let v: Double? = {
                guard let r, r.hasData == true, d <= today else { return nil }
                switch metric {
                case .off: return (r.offMin ?? 0) / 60
                case .load: return r.loadKwh
                case .grid: return r.importKwh
                case .battery: return r.socMin
                }
            }()
            out.append(Bar(date: d, value: v))
            guard let n = cal.date(byAdding: .day, value: 1, to: d) else { break }
            d = n
        }
        return out
    }

    /// One bar per hour from the day's 5-minute points: minutes without power, kWh, or the lowest charge.
    private func hourBars(_ p: DateInterval) -> [Bar] {
        let hours = (0..<24).map { p.start.addingTimeInterval(Double($0) * 3600) }
        guard let d = details[Fmt.isoDay.string(from: p.start)] else { return hours.map { Bar(date: $0, value: nil) } }
        let now = Date.now
        var vals = [Double?](repeating: nil, count: 24)
        let idx = { (t: Double) in Int((t - p.start.timeIntervalSince1970) / 3600) }
        switch metric {
        case .off:
            for (i, h) in hours.enumerated() where h < now {
                let hs = h.timeIntervalSince1970, he = min(hs + 3600, now.timeIntervalSince1970)
                vals[i] = d.outages.reduce(0) { acc, o in
                    guard o.count == 2 else { return acc }
                    return acc + max(0, min(o[1], he) - max(o[0], hs)) / 60
                }
            }
        case .load, .grid:
            let pts = d.points
            for (a, b) in zip(pts, pts.dropFirst()) {
                let i = idx(a.ts)
                guard (0..<24).contains(i) else { continue }
                let w = metric == .load ? a.loadW : a.gridW.map { max($0, 0) }
                guard let w else { continue }
                vals[i] = (vals[i] ?? 0) + w * min(b.ts - a.ts, 600) / 3_600_000
            }
        case .battery:
            for pt in d.points {
                let i = idx(pt.ts)
                guard (0..<24).contains(i), let s = pt.soc else { continue }
                vals[i] = min(vals[i] ?? 100, s)
            }
        }
        return hours.enumerated().map { Bar(date: $1, value: vals[$0]) }
    }

    private func format(_ v: Double?, _ m: Metric, perBar: Bool = false) -> (String, String) {
        guard let v else { return ("—", "") }
        switch m {
        case .off:
            if perBar && scale == .day { return ("\(Int(v.rounded()))", "хв") }
            return (Fmt.number(v), "год")
        case .load, .grid: return (Fmt.number(v, digits: v < 10 ? 1 : 0), "кВт·год")
        case .battery: return ("\(Int(v))", "% мін.")
        }
    }

    // MARK: view

    var body: some View {
        let t = totals(current)
        VStack(alignment: .leading, spacing: 14) {
            Picker("Масштаб", selection: $scale) {
                ForEach(Scale.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)

            HStack {
                Button { go(-1) } label: { Image(systemName: "chevron.left").frame(width: 32, height: 32) }
                    .disabled(step(-1) == nil)
                Spacer()
                Text(title).font(.headline).contentTransition(.numericText())
                Spacer()
                Button { go(1) } label: { Image(systemName: "chevron.right").frame(width: 32, height: 32) }
                    .disabled(step(1) == nil)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.series)

            tiles(t)
            if scale == .day, metric == .load, let d = details[Fmt.isoDay.string(from: current.start)] {
                // the day's consumption in full: grid / battery by hour, the usual line, cost, busiest hours
                HourlyConsumptionCard(detail: d, typical: typical, tariff: tariff, embedded: true, onSwipe: go)
                    .id(d.date)
                HStack {
                    Spacer()
                    Button("Графіки потужності й заряду") { showDetail = true }
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.series)
                }
            } else {
                chart
                caption
            }
        }
        .glassCard()
        .sensoryFeedback(.selection, trigger: scale)
        .sensoryFeedback(.selection, trigger: anchor)
        .onChange(of: scale) { _, s in
            picked = nil; anchor = clamp(anchor)
            // a day opens on its consumption, unless it is the outages of a day that had them
            if s == .day, metric != .load,
               !(metric == .off && (byDate[Fmt.isoDay.string(from: anchor)]?.offMin ?? 0) > 0) { metric = .load }
        }
        .sheet(isPresented: $showDetail) { DayDetailView(day: current.start, typical: typical, tariff: tariff) }
        .task(id: scale == .day ? Fmt.isoDay.string(from: current.start) : "") { await loadDay() }
    }

    private func tiles(_ t: Totals) -> some View {
        // a period in progress is compared with the same days of the previous one; today itself isn't compared
        let running = current.contains(.now)
        let elapsed = running ? (cal.dateComponents([.day], from: current.start, to: today).day ?? 0) + 1 : nil
        let prev = (scale == .day && running ? nil : step(-1).map { totals(period($0), days: elapsed) })
            .flatMap { Double($0.days) >= 0.8 * Double(t.days) ? $0 : nil }  // too little data then: no comparison
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(Metric.allCases) { m in
                let (v, unit) = format(t.value(m), m)
                let sub: String? = {
                    switch m {
                    case .off:
                        if t.days == 0 { return "немає даних" }
                        return t.outages == 0 ? "без відключень"
                            : "\(t.outages) відкл. · макс. \(Fmt.number(t.longestMin / 60)) год"
                    default: return delta(t.value(m), prev?.days ?? 0 > 0 ? prev?.value(m) : nil, m)
                    }
                }()
                Button { withAnimation(.snappy) { metric = m; picked = nil } } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(m.title, systemImage: m.symbol).font(.caption.weight(.semibold))
                            .foregroundStyle(metric == m ? Theme.series : .secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(v).font(.title3.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                            Text(unit).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(m == .off ? [sub, delta(t.value(m), prev?.days ?? 0 > 0 ? prev?.value(m) : nil, m)]
                                .compactMap { $0 }.joined(separator: "\n") : (sub ?? " "))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(metric == m ? Theme.series.opacity(0.12) : Color.primary.opacity(0.04)))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(metric == m ? Theme.series.opacity(0.5) : .clear, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// "+1,2 год до минулого тижня", with an arrow; nil when there's nothing to compare with.
    private func delta(_ now: Double?, _ before: Double?, _ m: Metric) -> String? {
        guard let now, let before else { return nil }
        let d = now - before
        let (v, unit) = format(abs(d), m)
        if abs(d) < (m == .battery ? 1 : 0.05) { return "як \(scale.previous)" }
        return "\(d > 0 ? "▲" : "▼") \(v) \(unit == "% мін." ? "п.п." : unit) до \(scale.previous)"
    }

    private var chart: some View {
        let data = bars
        let known = data.compactMap(\.value)
        let avg = known.isEmpty || scale == .day ? nil : known.reduce(0, +) / Double(known.count)
        let unit: Calendar.Component = scale == .day ? .hour : .day
        let selected = picked.flatMap { p in data.first { cal.isDate($0.date, equalTo: p, toGranularity: unit) } }
        let yMax = metric == .battery ? 100 : max(known.max() ?? 0, metric == .off && scale == .day ? 60 : 0.1)
        return Chart {
            ForEach(data) { b in
                BarMark(x: .value("Час", b.date, unit: unit),
                        y: .value(metric.title, b.value.map { max($0, yMax * 0.015) } ?? yMax * 0.015))
                    .foregroundStyle(b.value == nil ? Color.primary.opacity(0.06)
                                     : b.value == 0 ? Color.primary.opacity(0.18)
                                     : selected == nil || selected?.date == b.date ? barColor : barColor.opacity(0.35))
                    .cornerRadius(scale == .month ? 2 : 4)
            }
            if let avg {
                RuleMark(y: .value("Середнє", avg))
                    .foregroundStyle(Color.primary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartYScale(domain: 0...yMax * 1.05)
        .chartXAxis {
            switch scale {
            case .day:
                AxisMarks(values: .stride(by: .hour, count: 6)) { _ in
                    AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).locale(Fmt.uk), centered: false)
                }
            case .week:
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated).locale(Fmt.uk), centered: true)
                }
            case .month:
                AxisMarks(values: .stride(by: .day, count: 7)) { _ in
                    AxisValueLabel(format: .dateTime.day().locale(Fmt.uk), centered: true)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3])).foregroundStyle(.primary.opacity(0.12))
                AxisValueLabel().foregroundStyle(Color.secondary)
            }
        }
        .environment(\.timeZone, Fmt.kyiv)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { v in
                        if let d = date(at: v.location, proxy, geo) { drill(into: d) }
                    }.exclusively(before: SpatialTapGesture().onEnded { v in
                        guard let d = date(at: v.location, proxy, geo), d <= .now else { return }
                        // no animation: Swift Charts redraws the recoloured bars and briefly shows the old selection
                        var tx = Transaction(); tx.disablesAnimations = true
                        withTransaction(tx) { picked = picked.map { cal.isDate($0, equalTo: d, toGranularity: unit) } == true ? nil : d }
                    }))
                    .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { v in
                        guard abs(v.translation.width) > 2 * abs(v.translation.height), abs(v.translation.width) > 50 else { return }
                        go(v.translation.width < 0 ? 1 : -1)
                    })
                    .simultaneousGesture(MagnifyGesture().onEnded { v in
                        if v.magnification > 1.25 { zoom(in: true, at: date(at: v.startLocation, proxy, geo)) }
                        else if v.magnification < 0.8 { zoom(in: false, at: nil) }
                    })
            }
        }
        .frame(height: 170)
        .overlay(alignment: .topLeading) {
            if let avg {
                Label("сер. \(format(avg, metric, perBar: true).0) \(format(avg, metric, perBar: true).1) за день", systemImage: "line.horizontal.3")
                    .labelStyle(.titleOnly)
                    .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.background.opacity(0.6), in: Capsule())
                    .offset(y: -6)
            }
        }
        .overlay {
            if scale == .day, let s = dayStatus {
                Text(s).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .animation(.snappy, value: metric)
        .animation(.snappy, value: anchor)
    }

    private var barColor: Color { metric == .off ? Theme.critical : metric == .battery ? Theme.good : Theme.series }

    private var caption: some View {
        let unit: Calendar.Component = scale == .day ? .hour : .day
        let b = picked.flatMap { p in bars.first { cal.isDate($0.date, equalTo: p, toGranularity: unit) } }
        return Group {
            if let b {
                let (v, u) = format(b.value, metric, perBar: true)
                let when = scale == .day
                    ? "\(Fmt.time(b.date))–\(Fmt.time(b.date.addingTimeInterval(3600)))"
                    : Self.df("EE, d MMM").string(from: b.date)
                HStack {
                    Text("\(when) · \(metric.title.lowercased()): \(v) \(u)").monospacedDigit()
                    Spacer()
                    if scale != .day, b.value != nil {
                        Button("Відкрити день") { drill(into: b.date) }.font(.caption.weight(.semibold)).foregroundStyle(Theme.series)
                    }
                }
            } else if scale == .day {
                HStack {
                    Text("Торкнись години · гортай вбік — інший день")
                    Spacer()
                    Button("Погодинно і графіки") { showDetail = true }.font(.caption.weight(.semibold)).foregroundStyle(Theme.series)
                }
            } else {
                Text("Торкнись стовпчика · двічі — відкрити день · щипок — змінити масштаб")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    // MARK: actions

    private func date(at p: CGPoint, _ proxy: ChartProxy, _ geo: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame else { return nil }
        let x = p.x - geo[frame].origin.x
        guard let d: Date = proxy.value(atX: x) else { return nil }
        return d < current.start ? current.start : d >= current.end ? current.end.addingTimeInterval(-1) : d
    }

    private func clamp(_ d: Date) -> Date { min(max(cal.startOfDay(for: d), cal.startOfDay(for: earliest)), today) }

    private func go(_ n: Int) {
        guard let d = step(n) else { return }
        withAnimation(.snappy) { anchor = clamp(d); picked = nil }
    }

    private func drill(into d: Date) {
        guard scale != .day else { return }
        withAnimation(.snappy) { anchor = clamp(d); scale = .day; picked = nil }
    }

    private func zoom(in: Bool, at d: Date?) {
        withAnimation(.snappy) {
            if `in`, scale != .day {
                if let d { anchor = clamp(d) }
                scale = Scale(rawValue: scale.rawValue - 1) ?? scale
            } else if !`in`, scale != .month {
                scale = Scale(rawValue: scale.rawValue + 1) ?? scale
            }
            picked = nil
        }
    }

    private func loadDay() async {
        guard scale == .day else { return }
        let key = Fmt.isoDay.string(from: current.start)
        if let d = details[key], current.start != today || Date.now.timeIntervalSince1970 - (d.points.last?.ts ?? 0) < 600 {
            dayStatus = nil
            return
        }
        dayStatus = details[key] == nil ? "Завантажую…" : nil
        do {
            if let d = try await APIClient.shared.fetchDay(key) {
                details[key] = d
                dayStatus = nil
            } else {
                dayStatus = "Немає даних за цей день"
            }
        } catch {
            dayStatus = "Не вдалося завантажити"
        }
    }
}
