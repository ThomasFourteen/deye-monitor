import SwiftUI

/// Tab 1 — the one question that matters, answered at a glance.
struct NowView: View {
    @ObservedObject var store: Store

    @AppStorage("nowOrder") private var orderRaw = ""
    @AppStorage("nowHidden") private var hiddenRaw = ""
    @State private var arranging = false

    var body: some View {
        let live = store.response?.live
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if live != nil {
                    ForEach(NowBlock.ordered(orderRaw).filter { !NowBlock.hidden(hiddenRaw).contains($0) }) { b in
                        block(b)
                    }
                } else if let error = store.error {
                    Text(error).foregroundStyle(.secondary).glassCard()
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(.top, 120)
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .refreshable { await store.refresh() }
        .sheet(isPresented: $arranging) { NowArrangeSheet(orderRaw: $orderRaw, hiddenRaw: $hiddenRaw) }
    }

    @ViewBuilder private func block(_ b: NowBlock) -> some View {
        let live = store.response?.live
        let stats = store.response?.data
        let schedule = store.response?.schedule
        let state = PowerState(live)
        if let live {
            switch b {
            case .status:
                Hero(live: live, stats: stats, state: state, schedule: schedule).padding(.vertical, 10)
            case .battery:
                BatteryCard(live: live, stats: stats, state: state)
            case .flow:
                PowerFlowCard(live: live)
            case .outage:
                if state == .off, live.soc != nil { OutageModeCard(live: live, stats: stats, schedule: schedule) }
            case .schedule:
                if let schedule { ScheduleCard(schedule: schedule, live: live, stats: stats) }
                else if let stats { TodayCard(outages: stats.outages ?? [], accent: state.accent) }
            case .week:
                if let stats { WeekGlance(week: stats.week) }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { arranging = true } label: {
                Label("Блоки", systemImage: "rectangle.stack")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            .tint(.secondary)
            .accessibilityLabel("Порядок блоків")
            Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Fmt.uk)))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            if let u = store.response?.live?.updatedDate {
                // how current the picture is matters more than anything else on this screen
                let old = Date.now.timeIntervalSince(u) > Fmt.staleAfter
                Label("дані о \(Fmt.time(u)) · \(Fmt.age(u))", systemImage: old ? "exclamationmark.triangle.fill" : "antenna.radiowaves.left.and.right")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(old ? Theme.warning : .secondary)
                    .labelStyle(.titleAndIcon)
            }
        }
        .padding(.top, 8)
    }
}

// MARK: - Hero: state word + a ticking counter

private struct Hero: View {
    let live: Live
    let stats: Stats?
    let state: PowerState
    let schedule: Schedule?

    private var since: Date? {
        if let s = live.sinceDate { return s }
        if live.gridOn == false, let open = stats?.outages?.last(where: { $0.end == nil }) { return open.startDate }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: state.symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(state.accent)
                    .symbolEffect(.pulse, options: .repeating, isActive: state != .on)
                    .frame(width: 40, height: 40)
                    .modifier(GlassCircle())
                Text(state.title)
                    .font(.display(22))
            }
            if state == .unknown, let u = live.updatedDate {
                Text("останні дані о \(Fmt.time(u))").font(.display(40)).monospacedDigit()
                Text("Схоже, у квартирі немає світла й інтернету").font(.subheadline).foregroundStyle(.secondary)
            } else if let since {
                // minutes, not ticking seconds: calmer, and the minute is what matters here
                TimelineView(.everyMinute) { ctx in
                    Text(Fmt.duration(ctx.date.timeIntervalSince(since)))
                }
                    .font(.display(64, .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text("\(state == .on ? "з" : "вимкнули о") \(Fmt.time(since))"
                     + (live.voltage.map { state == .on ? " · \(Int($0)) В" : "" } ?? ""))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if state == .off, let end = schedule?.plannedEnd(since: since), end > .now {
                    TimelineView(.everyMinute) { ctx in
                        Text("за графіком увімкнуть о \(Fmt.time(end)) · через \(Fmt.duration(end.timeIntervalSince(ctx.date)))")
                    }
                        .font(.headline).monospacedDigit()
                }
                if state == .off, let end = schedule?.plannedEnd(since: since), end <= .now {
                    Text("за графіком мали увімкнути о \(Fmt.time(end)) — запізнюються на \(Fmt.duration(Date.now.timeIntervalSince(end)))")
                        .font(.subheadline).foregroundStyle(Theme.warning)
                }
                if state == .off, schedule?.isEmergency(startedAt: since) == true {
                    Label(schedule?.today?.status == "EmergencyShutdowns" ? "екстрені відключення — графік не діє"
                                                                          : "аварійне відключення — у графіку його немає",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warning)
                }
            } else if live.beyondDay == true {
                Text("понад добу").font(.display(44))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct GlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Circle())
        } else {
            content.background(.ultraThinMaterial, in: Circle())
        }
    }
}

// MARK: - Battery

private struct BatteryCard: View {
    let live: Live
    let stats: Stats?
    let state: PowerState
    @AppStorage("minSoc") private var minSoc = BatteryMath.defaultMinSoc
    @State private var open = false

    var body: some View {
        let soc = live.soc
        let bp = live.batteryPower ?? 0
        let math = BatteryMath(live: live, stats: stats, minSoc: minSoc)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel(text: "Батарея")
                Spacer()
                if let t = live.batteryTemp {
                    Label("\(Int(t))°", systemImage: "thermometer.medium").font(.caption).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            if let soc {
                HStack(alignment: .lastTextBaseline) {
                    Metric(value: "\(Int(soc))", unit: "%", size: 44)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(bp < -20 ? (soc >= 99 && -bp < 300 ? "повна · підтримується" : "заряджається")
                             : math.isDischarging ? "розряджається" : "у спокої")
                            .font(.subheadline.weight(.medium))
                        if math.offGrid {
                            Text("≈ \(Int(math.realDraw(flatLoad: live.load ?? 0))) Вт").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        } else if abs(bp) > 20 || math.isDischarging {
                            Text("\(Int(abs(bp))) Вт").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                        if live.gridOn == true, bp > 20, (live.gridPower ?? 0) < 30 {
                            Text("світло є, інвертор ще не перемкнувся").font(.caption).foregroundStyle(Theme.warning)
                        }
                    }
                }
                CapsuleMeter(fraction: soc / 100, tint: Theme.soc(soc))
                HStack {
                    // off-grid the runtime lives in «Режим без світла» only
                    if let h = math.hoursToFull {
                        Label("повна через \(Fmt.duration(h * 3600))", systemImage: "bolt.fill")
                    } else if live.gridOn == true, let h = math.hours(flatLoad: live.load ?? 0) {
                        Label("без світла вистачить ≈ \(Fmt.duration(h * 3600))", systemImage: "hourglass")
                    }
                    Spacer()
                    if let kwh = math.usableKwh {
                        Text("\(Fmt.number(kwh)) кВт·год").foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .font(.subheadline.weight(.medium))
            } else {
                Text("немає даних від BMS").font(.display(22)).foregroundStyle(.secondary)
            }
            Divider().opacity(0.4)
            // what the flat draws right now, next to what is left
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Споживання зараз", systemImage: "house.fill").font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Metric(value: live.load.map { "\(Int($0))" } ?? "—", unit: "Вт", size: 30)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    if let kwh = live.today?.consumptionKwh {
                        Text("сьогодні \(Fmt.number(kwh)) кВт·год").font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                    if live.gridOn == true, let imp = live.today?.importedKwh {
                        Text("з мережі \(Fmt.number(imp)) кВт·год").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    } else if live.gridOn == false {
                        Text("усе — з батареї").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .glassCard()
        .contentShape(Rectangle())
        .onTapGesture { open = true }
        .sheet(isPresented: $open) { BatteryDetailView(live: live, stats: stats) }
    }
}

// MARK: - Power flow

// MARK: - Today

struct TodayCard: View {
    let outages: [Outage]
    let accent: Color

    var body: some View {
        let cal = Fmt.kyivCalendar
        let now = Date.now
        let dayStart = cal.startOfDay(for: now)
        let segs = outages.compactMap { o -> (Date, Date)? in
            let s = max(o.startDate, dayStart), e = min(o.endDate ?? now, now)
            return e > s ? (s, e) : nil
        }
        let total = segs.reduce(0) { $0 + $1.1.timeIntervalSince($1.0) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel(text: "Сьогодні")
                Spacer()
                Text(total > 0 ? "без світла \(Fmt.duration(total))" : "без відключень")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                let w = geo.size.width
                let x = { (d: Date) in CGFloat(d.timeIntervalSince(dayStart) / 86400) * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.07))
                    Capsule().fill(Theme.good.opacity(0.35)).frame(width: max(6, x(now)))
                    ForEach(Array(segs.enumerated()), id: \.offset) { _, seg in
                        Capsule().fill(Theme.critical).frame(width: max(4, x(seg.1) - x(seg.0))).offset(x: x(seg.0))
                    }
                    Circle().fill(.primary).frame(width: 6, height: 6).offset(x: x(now) - 3)
                }
            }
            .frame(height: 12)
            HStack {
                ForEach(["00", "06", "12", "18", "24"], id: \.self) { h in
                    Text(h).font(.caption2).foregroundStyle(.tertiary)
                    if h != "24" { Spacer() }
                }
            }
        }
        .glassCard()
    }
}

private struct WeekGlance: View {
    let week: WeekStats?

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "7 днів")
                Metric(value: Fmt.number(week?.offH), unit: "год", size: 26)
                Text("без світла").font(.caption).foregroundStyle(.secondary)
            }
            .glassCard(radius: 24, padding: 16)
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "Найдовше")
                Metric(value: Fmt.number(week?.longestH), unit: "год", size: 26)
                Text("за 7 днів").font(.caption).foregroundStyle(.secondary)
            }
            .glassCard(radius: 24, padding: 16)
        }
    }
}

// MARK: - Order of blocks

enum NowBlock: String, CaseIterable, Identifiable {
    case battery, flow, status, outage, schedule, week
    var id: String { rawValue }

    var title: String {
        switch self {
        case .battery: "Батарея і споживання"
        case .flow: "Схема і потік енергії"
        case .status: "Світло є / немає, таймер"
        case .outage: "Режим без світла"
        case .schedule: "Графік на сьогодні"
        case .week: "7 днів"
        }
    }
    var symbol: String {
        switch self {
        case .battery: "battery.75percent"
        case .flow: "point.3.connected.trianglepath.dotted"
        case .status: "bolt.fill"
        case .outage: "bolt.slash"
        case .schedule: "calendar"
        case .week: "chart.bar"
        }
    }
    var note: String? { self == .outage ? "видно лише коли світла немає" : nil }

    /// The saved order, with any block a newer version added appended at the end.
    static func ordered(_ raw: String) -> [NowBlock] {
        var list = raw.split(separator: ",").compactMap { NowBlock(rawValue: String($0)) }
        for b in allCases where !list.contains(b) { list.append(b) }
        return list
    }
    static func hidden(_ raw: String) -> Set<NowBlock> {
        Set(raw.split(separator: ",").compactMap { NowBlock(rawValue: String($0)) })
    }
}

private struct NowArrangeSheet: View {
    @Binding var orderRaw: String
    @Binding var hiddenRaw: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let order = NowBlock.ordered(orderRaw)
        let hidden = NowBlock.hidden(hiddenRaw)
        NavigationStack {
            List {
                Section {
                    ForEach(order) { b in
                        HStack(spacing: 12) {
                            Image(systemName: b.symbol).frame(width: 24).foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(b.title)
                                if let n = b.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { !hidden.contains(b) },
                                set: { on in
                                    var h = hidden
                                    if on { h.remove(b) } else { h.insert(b) }
                                    hiddenRaw = h.map(\.rawValue).sorted().joined(separator: ",")
                                }))
                            .labelsHidden()
                        }
                    }
                    .onMove { from, to in
                        var o = order
                        o.move(fromOffsets: from, toOffset: to)
                        orderRaw = o.map(\.rawValue).joined(separator: ",")
                    }
                } footer: {
                    Text("Перетягни ≡, щоб змінити порядок. Вимикач ховає блок.")
                }
                Section {
                    Button("Як було спочатку") { orderRaw = ""; hiddenRaw = "" }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Блоки на «Зараз»")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
