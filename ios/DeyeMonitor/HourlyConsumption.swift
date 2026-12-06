import Charts
import SwiftUI

/// One hour of a day, integrated from the 5-minute points.
struct HourStat: Identifiable {
    let hour: Int
    let start: Date
    var wh = 0.0          // consumed by the reserve lines
    var gridWh = 0.0      // of it: from the grid
    var batteryWh = 0.0   // of it: from the battery
    var peakW = 0.0
    var offMin = 0.0
    var seconds = 0.0     // covered by data
    var id: Int { hour }
    var avgW: Double? { seconds > 0 ? wh * 3600 / seconds : nil }
    var hasData: Bool { seconds > 0 }

    static func compute(_ d: DayDetail) -> [HourStat] {
        let s0 = d.start
        var out = (0..<24).map { HourStat(hour: $0, start: Date(timeIntervalSince1970: s0 + Double($0) * 3600)) }
        for (a, b) in zip(d.points, d.points.dropFirst()) {
            guard let load = a.loadW else { continue }
            let i = Int((a.ts - s0) / 3600)
            guard (0..<24).contains(i) else { continue }
            let dt = min(b.ts - a.ts, 600)
            guard dt > 0 else { continue }
            let fromBattery = min(max(a.batteryW ?? 0, 0), load)   // battery power > 0: discharging
            out[i].wh += load * dt / 3600
            out[i].batteryWh += fromBattery * dt / 3600
            out[i].gridWh += (load - fromBattery) * dt / 3600
            out[i].peakW = max(out[i].peakW, load)
            out[i].seconds += dt
        }
        if let last = d.points.last, let load = last.loadW {   // the last point has no successor: count it as a peak only
            let i = Int((last.ts - s0) / 3600)
            if (0..<24).contains(i) { out[i].peakW = max(out[i].peakW, load) }
        }
        let now = Date.now.timeIntervalSince1970
        for o in d.outages where o.count == 2 {
            for i in 0..<24 {
                let hs = s0 + Double(i) * 3600, he = min(hs + 3600, now)
                guard he > hs else { continue }
                out[i].offMin += max(0, min(o[1], he) - max(o[0], hs)) / 60
            }
        }
        return out
    }
}

/// Hour-by-hour consumption of the reserve lines: where it came from (grid / battery), the busiest hours,
/// the night-time background, and a table with every hour.
struct HourlyConsumptionCard: View {
    let detail: DayDetail
    /// Average load by local hour over the last 14 days (W ≈ Wh per hour), for the "typical" line.
    var typical: [Double?]? = nil
    var tariff: Double? = nil
    /// Inside another card: no background or title of its own.
    var embedded = false
    var onSwipe: ((Int) -> Void)? = nil
    @State private var picked: Int?
    @State private var showTable = false

    private var hours: [HourStat] { HourStat.compute(detail) }

    var body: some View {
        let hs = hours
        let known = hs.filter(\.hasData)
        let total = known.reduce(0) { $0 + $1.wh }
        let battery = known.reduce(0) { $0 + $1.batteryWh }
        let top = known.sorted { $0.wh > $1.wh }.prefix(3)
        let night = known.filter { $0.hour < 6 }.compactMap(\.avgW)
        let base = night.isEmpty ? nil : night.sorted()[night.count / 2]
        let typ = (typical ?? []).count == 24 ? typical! : nil
        let maxWh = max(known.map(\.wh).max() ?? 0, typ?.compactMap { $0 }.max() ?? 0, 1)
        let gridTotal = known.reduce(0) { $0 + $1.gridWh }
        // hours well above the usual for that hour (at least 300 Wh more and twice as much)
        let unusual = known.filter { h in
            guard let t = typ?[h.hour] else { return false }
            return h.wh > max(2 * t, t + 300)
        }

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if !embedded { SectionLabel(text: "Споживання погодинно") }
                Spacer()
                legendDot("мережа", Theme.series)
                legendDot("батарея", Theme.warning)
                if typ != nil {
                    HStack(spacing: 4) {
                        Capsule().fill(Color.primary.opacity(0.55)).frame(width: 10, height: 2)
                        Text("типово").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            if known.isEmpty {
                Text("Немає даних за цей день").font(.footnote).foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(hs) { h in
                        BarMark(x: .value("Година", h.start, unit: .hour), y: .value("Вт·год", h.gridWh))
                            .foregroundStyle(by: .value("Джерело", "мережа"))
                            .opacity(picked == nil || picked == h.hour ? 1 : 0.35)
                        BarMark(x: .value("Година", h.start, unit: .hour), y: .value("Вт·год", h.batteryWh))
                            .foregroundStyle(by: .value("Джерело", "батарея"))
                            .opacity(picked == nil || picked == h.hour ? 1 : 0.35)
                    }
                    if let typ {
                        ForEach(hs) { h in
                            if let t = typ[h.hour] {
                                LineMark(x: .value("Година", h.start.addingTimeInterval(1800)), y: .value("Вт·год", t),
                                         series: .value("Лінія", "типово"))
                                    .foregroundStyle(Color.primary.opacity(0.55))
                                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                                    .interpolationMethod(.monotone)
                            }
                        }
                    } else if let base {
                        RuleMark(y: .value("Фон", base))
                            .foregroundStyle(Color.primary.opacity(0.3))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartForegroundStyleScale(["мережа": Theme.series, "батарея": Theme.warning])
                .chartYScale(domain: 0...maxWh * 1.08)
                .chartLegend(.hidden)
                .chartXScale(domain: Date(timeIntervalSince1970: detail.start)...Date(timeIntervalSince1970: detail.start + 86400))
                .chartXAxis {
                    AxisMarks(values: .stride(by: .hour, count: 3)) { _ in
                        AxisValueLabel(format: .dateTime.hour(.twoDigits(amPM: .omitted)).locale(Fmt.uk), centered: false)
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
                            .gesture(SpatialTapGesture().onEnded { v in
                                guard let frame = proxy.plotFrame,
                                      let d: Date = proxy.value(atX: v.location.x - geo[frame].origin.x) else { return }
                                let h = Int((d.timeIntervalSince1970 - detail.start) / 3600)
                                guard (0..<24).contains(h), hs[h].hasData else { picked = nil; return }
                                picked = picked == h ? nil : h      // no animation: recolouring bars in a Chart flickers
                            })
                            .simultaneousGesture(DragGesture(minimumDistance: 24).onEnded { v in
                                guard let onSwipe, abs(v.translation.width) > 2 * abs(v.translation.height),
                                      abs(v.translation.width) > 50 else { return }
                                picked = nil
                                onSwipe(v.translation.width < 0 ? 1 : -1)
                            })
                    }
                }
                .frame(height: 160)
                .sensoryFeedback(.selection, trigger: picked)

                if let p = picked {
                    hourSummary(hs[p])
                } else {
                    Text(typ != nil ? "Торкнись години — деталі. Лінія — звичне споживання за 2 тижні."
                                    : "Торкнись години — деталі. Пунктир — фон уночі.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    fact("За день", kwh(total), [
                        battery > 1 ? "\(Int((battery / max(total, 1) * 100).rounded())) % з батареї" : "усе з мережі",
                        tariff.map { "≈ \(uah(gridTotal * $0 / 1000))" },
                    ].compactMap { $0 }.joined(separator: " · "))
                    fact("Фон уночі", base.map { "\(Int($0.rounded())) Вт" } ?? "—",
                         base.map { "≈ \(Fmt.number($0 * 24 / 1000, digits: 1)) кВт·год за добу" } ?? "00–06")
                }

                if !unusual.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.warning)
                        Text("Незвично багато\n" + unusual.map { h in
                            "\(String(format: "%02d–%02d", h.hour, (h.hour + 1) % 24)): \(wh(h.wh)) замість ≈ \(wh(typ?[h.hour] ?? 0))"
                        }.joined(separator: "\n"))
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.warning.opacity(0.1)))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Найбільше").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(top)) { h in
                        Button { picked = h.hour } label: {
                            HStack(spacing: 8) {
                                Text(range(h)).monospacedDigit().frame(width: 92, alignment: .leading)
                                GeometryReader { g in
                                    Capsule().fill(Theme.series.opacity(0.7)).frame(width: max(4, g.size.width * h.wh / maxWh))
                                }
                                .frame(height: 6)
                                Text(wh(h.wh)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.footnote)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                DisclosureGroup(isExpanded: $showTable) {
                    hourTable(hs, maxWh: maxWh)
                } label: {
                    Text("Усі години").font(.subheadline.weight(.semibold))
                }
                .tint(Theme.series)

                Text("Лише резервні лінії: плиту, кондиціонери та інше поза інвертором він не бачить.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .modifier(CardChrome(embedded: embedded))
    }

    // MARK: pieces

    private func hourSummary(_ h: HourStat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(range(h)).font(.subheadline.weight(.semibold)).monospacedDigit()
                Spacer()
                Text(wh(h.wh)).font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            Text([
                h.avgW.map { "сер. \(Int($0.rounded())) Вт" },
                "макс. \(Int(h.peakW.rounded())) Вт",
                h.batteryWh >= 1 ? "з батареї \(wh(h.batteryWh))" : nil,
                h.offMin >= 1 ? "без світла \(Int(h.offMin.rounded())) хв" : nil,
                tariff.map { "≈ \(uah(h.gridWh * $0 / 1000))" },
                (typical?.count == 24 ? typical?[h.hour] : nil).map { "зазвичай \(wh($0))" },
            ].compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.04)))
    }

    private func hourTable(_ hs: [HourStat], maxWh: Double) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Година").frame(width: 56, alignment: .leading)
                Spacer()
                Text(tariff != nil ? "₴" : "сер.").frame(width: 52, alignment: .trailing)
                Text("макс.").frame(width: 56, alignment: .trailing)
                Text("Вт·год").frame(width: 56, alignment: .trailing)
            }
            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.vertical, 6)
            ForEach(hs) { h in
                HStack {
                    HStack(spacing: 4) {
                        Text(String(format: "%02d:00", h.hour))
                        if h.offMin >= 1 { Image(systemName: "bolt.slash.fill").font(.system(size: 9)).foregroundStyle(Theme.critical) }
                    }
                    .frame(width: 56, alignment: .leading)
                    GeometryReader { g in
                        HStack(spacing: 0) {
                            Rectangle().fill(Theme.series.opacity(0.55)).frame(width: g.size.width * h.gridWh / maxWh)
                            Rectangle().fill(Theme.warning.opacity(0.7)).frame(width: g.size.width * h.batteryWh / maxWh)
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 5)
                    Text(!h.hasData ? "—" : tariff.map { Fmt.number(h.gridWh * $0 / 1000, digits: 2) }
                         ?? h.avgW.map { "\(Int($0.rounded()))" } ?? "—").frame(width: 52, alignment: .trailing)
                    Text(h.hasData ? "\(Int(h.peakW.rounded()))" : "—").frame(width: 56, alignment: .trailing)
                    Text(h.hasData ? "\(Int(h.wh.rounded()))" : "—").frame(width: 56, alignment: .trailing)
                }
                .font(.caption).monospacedDigit()
                .foregroundStyle(h.hasData ? .primary : .tertiary)
                .padding(.vertical, 4)
                .background(picked == h.hour ? Theme.series.opacity(0.1) : .clear)
                .contentShape(Rectangle())
                .onTapGesture { if h.hasData { picked = h.hour } }
            }
        }
    }

    private func fact(_ title: String, _ value: String, _ note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
            Text(note).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)))
    }

    private func legendDot(_ name: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(name).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func range(_ h: HourStat) -> String { String(format: "%02d:00–%02d:00", h.hour, (h.hour + 1) % 24) }
    private func wh(_ v: Double) -> String { v >= 1000 ? kwh(v) : "\(Int(v.rounded())) Вт·год" }
    private func uah(_ v: Double) -> String { v < 10 ? "\(Fmt.number(v, digits: 1)) ₴" : "\(Int(v.rounded())) ₴" }
    private func kwh(_ v: Double) -> String { "\(Fmt.number(v / 1000, digits: 2)) кВт·год" }
}

private struct CardChrome: ViewModifier {
    let embedded: Bool
    func body(content: Content) -> some View {
        if embedded { content } else { content.glassCard() }
    }
}
