import SwiftUI
import WidgetKit

/// Today's YASNO schedule and what really happened, on one track — like the app's timeline.
struct ScheduleWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ScheduleWidget", provider: PowerProvider()) { entry in
            ScheduleWidgetView(entry: entry)
                .environment(\.locale, Fmt.uk)
        }
        .configurationDisplayName("Графік на сьогодні")
        .description("План відключень YASNO і фактичні відключення на одній шкалі.")
        .supportedFamilies([.systemMedium, .systemLarge, .accessoryRectangular])
    }
}

struct ScheduleWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var scheme
    let entry: PowerEntry

    private var now: Date { entry.date }
    private var state: PowerState { PowerState(entry.live) }
    private var schedule: Schedule? { entry.schedule }
    private var dayStart: Date { entry.schedule?.today?.start ?? Fmt.kyivCalendar.startOfDay(for: now) }
    private var planned: [DateInterval] {
        guard let d = schedule?.today, d.applies else { return [] }
        return d.intervals
    }
    private var since: Date? {
        if let s = entry.live?.sinceDate { return s }
        return entry.outagesToday.last(where: { $0.end == nil })?.startDate
    }

    /// The line that answers "what next?".
    private var headline: (String, String?, Color) {
        guard let schedule else { return (state.title, "графіка немає", state.accent) }
        if schedule.today?.status == "EmergencyShutdowns" {
            return ("Екстрені відключення", "графік зараз не діє", Theme.warning)
        }
        if state == .off {
            if let s = since, schedule.isEmergency(startedAt: s) == true {
                return ("Аварійне відключення", "у графіку його немає", Theme.warning)
            }
            if let end = schedule.plannedEnd(now: now, since: since), end > now {
                return ("Без світла до \(Fmt.time(end))", "за графіком · ще \(Fmt.duration(end.timeIntervalSince(now)))", Theme.critical)
            }
            return ("Без світла", since.map { "з \(Fmt.time($0))" }, Theme.critical)
        }
        if let slot = schedule.currentSlot(now: now) {
            return ("Світло є", "хоча за графіком відключення до \(Fmt.slotEnd(slot))", Theme.good)
        }
        if let next = schedule.nextPlanned(after: now), next.start < dayStart.addingTimeInterval(86400 + 6 * 3600) {
            return ("Відключення о \(Fmt.time(next.start))", "через \(Fmt.duration(next.start.timeIntervalSince(now))) · до \(Fmt.slotEnd(next))", Theme.good)
        }
        return ("Сьогодні без відключень", "за графіком", Theme.good)
    }

    var body: some View {
        let (title, sub, tint) = headline
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.7).widgetAccentable()
                if let sub { Text(sub).font(.caption).lineLimit(1).minimumScaleFactor(0.7) }
                track(height: 8, labels: false, accessory: true)
            }
        default:
            VStack(alignment: .leading, spacing: family == .systemLarge ? 14 : 8) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(.headline, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
                        if let sub {
                            Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    Spacer()
                    Label(entry.live?.soc.map { "\(Int($0))%" } ?? "—", systemImage: Fmt.batterySymbol(entry.live?.soc))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary).monospacedDigit()
                }
                .foregroundStyle(.primary)
                .overlay(alignment: .topLeading) {
                    Capsule().fill(tint).frame(width: 3).offset(x: -8).padding(.vertical, 2)
                }
                .padding(.leading, 8)
                track(height: family == .systemLarge ? 64 : 34, labels: true, accessory: false)
                if family == .systemLarge {
                    dayLine("Сьогодні", schedule?.today)
                    dayLine("Завтра", schedule?.tomorrow)
                    Spacer(minLength: 0)
                    if !entry.days7.isEmpty { week }
                    legend
                } else {
                    dayLine("Завтра", schedule?.tomorrow)
                }
            }
            .containerBackground(for: .widget) {
                ZStack {
                    scheme == .dark ? Color(hex: 0x111213) : Color(hex: 0xf7f7f4)
                    RadialGradient(colors: [tint.opacity(scheme == .dark ? 0.4 : 0.22), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: 200)
                }
            }
        }
    }

    /// 24 h: planned slots dashed, real outages solid (amber when unplanned), a line at "now".
    private func track(height: CGFloat, labels: Bool, accessory: Bool) -> some View {
        VStack(spacing: 3) {
            Canvas { ctx, size in
                let w = size.width, h = size.height
                let x = { (d: Date) in CGFloat(min(max(d.timeIntervalSince(dayStart) / 86400, 0), 1)) * w }
                let base = Path(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: min(6, h / 2))
                ctx.fill(base, with: .color(.primary.opacity(accessory ? 0.25 : 0.07)))
                if !accessory {
                    for hr in [6, 12, 18] {
                        let xx = w * CGFloat(hr) / 24
                        ctx.stroke(Path { $0.move(to: .init(x: xx, y: 0)); $0.addLine(to: .init(x: xx, y: h)) },
                                   with: .color(.primary.opacity(0.08)), lineWidth: 1)
                    }
                }
                for i in planned {
                    let r = CGRect(x: x(i.start), y: 0, width: max(2, x(i.end) - x(i.start)), height: h)
                    let p = Path(roundedRect: r, cornerRadius: min(5, h / 2))
                    if accessory {
                        ctx.fill(p, with: .color(.primary.opacity(0.45)))
                    } else {
                        ctx.fill(p, with: .color(Theme.critical.opacity(0.16)))
                        ctx.stroke(p, with: .color(Theme.critical.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                }
                let inset = accessory ? 0 : h * 0.28
                for o in entry.outagesToday {
                    let s = max(o.startDate, dayStart), e = min(o.endDate ?? now, now)
                    guard e > s else { continue }
                    let r = CGRect(x: x(s), y: inset, width: max(2, x(e) - x(s)), height: h - 2 * inset)
                    let color: Color = accessory ? .primary
                        : schedule?.isEmergency(startedAt: o.startDate) == true ? Theme.warning : Theme.critical
                    ctx.fill(Path(roundedRect: r, cornerRadius: min(4, r.height / 2)), with: .color(color))
                }
                let nx = x(now)
                ctx.fill(Path(roundedRect: CGRect(x: nx - 1, y: -1, width: 2, height: h + 2), cornerRadius: 1),
                         with: .color(accessory ? .primary : state == .off ? Theme.critical : Theme.good))
            }
            .frame(height: height)
            if labels {
                HStack {
                    ForEach(["00", "06", "12", "18", "24"], id: \.self) { t in
                        Text(t).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                        if t != "24" { Spacer() }
                    }
                }
            }
        }
    }

    private func dayLine(_ title: String, _ day: ScheduleDay?) -> some View {
        let text: String = {
            guard let day else { return "графік ще не опубліковано" }
            guard day.applies else { return day.statusText }
            let slots = day.intervals
            return slots.isEmpty ? "без відключень" : slots.map(Fmt.slot).joined(separator: ", ")
        }()
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title).font(.caption2.weight(.semibold))
            Text(text).font(.caption2).foregroundStyle(.secondary).lineLimit(family == .systemLarge ? 2 : 1)
                .minimumScaleFactor(0.7)
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.critical.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    .frame(width: 14, height: 8)
                Text("за графіком")
            }
            HStack(spacing: 4) { Capsule().fill(Theme.critical).frame(width: 14, height: 5); Text("фактично") }
            HStack(spacing: 4) { Capsule().fill(Theme.warning).frame(width: 14, height: 5); Text("аварійно") }
            Spacer(minLength: 4)
            if let u = entry.live?.updatedDate { Text("о \(Fmt.time(u))") }
        }
        .font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
    }

    /// Hours without power, each of the last 7 days.
    private var week: some View {
        let maxH = max(entry.days7.compactMap(\.offMin).max() ?? 0, 60) / 60
        let total = entry.days7.compactMap(\.offMin).reduce(0, +) / 60
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Останні 7 днів").font(.caption2.weight(.semibold))
                Spacer()
                Text("без світла \(Fmt.number(total)) год").font(.caption2).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(entry.days7) { d in
                    let h = (d.offMin ?? 0) / 60
                    VStack(spacing: 3) {
                        Text(h >= 0.1 ? Fmt.number(h) : "").font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary).monospacedDigit()
                        RoundedRectangle(cornerRadius: 3)
                            .fill(h > 0 ? Theme.critical.opacity(0.8) : Color.primary.opacity(0.12))
                            .frame(height: max(3, CGFloat(h / maxH) * 44))
                        Text(d.day.formatted(.dateTime.weekday(.abbreviated).locale(Fmt.uk)))
                            .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

#Preview(as: .systemMedium) {
    ScheduleWidget()
} timeline: {
    PowerEntry.placeholder
}
