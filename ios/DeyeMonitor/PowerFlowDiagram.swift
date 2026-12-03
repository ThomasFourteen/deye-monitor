import SwiftUI

/// «Схема і потік енергії», drawn the way the flat is actually wired:
///
///   Мережа ──●── Плита, кондиціонери (лише від мережі:, духовка, кондиціонери — інвертор їх не бачить)
///            │
///   Батарея ── Інвертор ── Резерв (світло, розетки, холодильник, роутер)
///
/// With the grid present the inverter passes it straight through to the reserve lines and only tops up the
/// battery; without it the battery feeds the reserve lines and the rest of the flat is dark. Every live line
/// carries its power in watts, gets thicker with it, and its pulses run faster the more flows.
struct PowerFlowCard: View {
    let live: Live
    private var selfUseW: Double { live.selfUseW ?? BatteryMath.defaultSelfUseW }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionLabel(text: "Схема і потік енергії")
                Spacer()
                if let u = live.updatedDate {
                    Text(Fmt.time(u)).font(.caption).foregroundStyle(.tertiary).monospacedDigit()
                }
            }
            PowerFlowDiagram(live: live).frame(height: 268)
            Text(caption).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .glassCard()
    }
}

private extension PowerFlowCard {
    var caption: String {
        let load = Int(live.load ?? 0), bp = live.batteryPower ?? 0
        let heavy = " Угорі праворуч — плита, духовка, кондиціонери, теплі підлоги: вони підключені лише до мережі, " +
            "без батареї, тож при відключенні не працюють, а їхнього споживання інвертор не бачить."
        if live.gridOn == true, bp > 20, (live.gridPower ?? 0) < 30 {
            return "Світло щойно дали: інвертор спершу перевіряє мережу (зазвичай 1–5 хв) і поки живить квартиру " +
                "від батареї (\(Int(bp)) Вт). Потім перемкнеться на мережу сам." + heavy
        }
        if live.gridOn == true {
            let own = max(0, Int((live.gridPower ?? 0) - (live.load ?? 0)))
            let battery = bp < -20 && (live.soc ?? 0) < 99 ? "заряджає батарею" : "тримає батарею повною"
            return "Світло є: резервні лінії (\(load) Вт) беруть мережу через інвертор напряму. Інвертор \(battery)" +
                (own > 5 ? " (ще ≈ \(own) Вт)." : ".") + heavy
        }
        if live.soc == nil { return "Світла немає, даних від батареї теж." }
        let draw = Int(live.drawW ?? max(Double(load) + selfUseW, bp))
        return "Світла немає: працюють лише резервні лінії. Батарея віддає ≈ \(draw) Вт — \(load) Вт квартира " +
            "і ≈ \(Int(selfUseW)) Вт сам інвертор." + heavy
    }
}

private struct Flow {
    enum Kind { case moving, powered, dead }
    var kind: Kind
    var forward = true      // along the path as drawn
    var color: Color = .primary
    var watts: Double = 0
}

struct PowerFlowDiagram: View {
    let live: Live
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var gridOn: Bool { live.gridOn == true }
    /// The grid is back but the inverter is still checking it before it switches over, so the battery feeds the flat.
    private var switching: Bool { gridOn && bp > 20 && gp < 30 }
    private var gp: Double { live.gridPower ?? 0 }
    private var bp: Double { live.batteryPower ?? 0 }
    private var load: Double { live.load ?? 0 }
    /// What really leaves the battery off-grid (the raw reading is noisy at low draw).
    private var batteryW: Double { gridOn ? bp : (live.drawW ?? bp) }

    private var gridFlow: Flow {
        guard gridOn else { return Flow(kind: .dead) }
        return gp > 5 ? Flow(kind: .moving, color: Theme.good, watts: gp) : Flow(kind: .powered)
    }
    private var nonReserveFlow: Flow { gridOn ? Flow(kind: .powered) : Flow(kind: .dead) }
    private var loadFlow: Flow {
        load > 5 ? Flow(kind: .moving, color: gridOn && !switching ? Theme.good : Theme.warning, watts: load)
                 : Flow(kind: gridOn || live.soc != nil ? .powered : .dead)
    }
    private var batteryFlow: Flow {
        guard live.soc != nil else { return Flow(kind: .dead) }
        if !gridOn { return load > 5 ? Flow(kind: .moving, color: Theme.warning, watts: batteryW) : Flow(kind: .powered) }
        guard abs(bp) > 20 else { return Flow(kind: .powered) }
        // forward = battery → inverter (discharge)
        return Flow(kind: .moving, forward: bp > 0, color: bp > 0 ? Theme.warning : Theme.good, watts: abs(bp))
    }

    var body: some View {
        GeometryReader { geo in
            let L = Layout(size: geo.size)
            ZStack {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { t in
                    let time = t.date.timeIntervalSinceReferenceDate
                    Canvas { ctx, _ in
                        draw(&ctx, L.nonReservePath, nonReserveFlow, time)
                        draw(&ctx, L.gridPath, gridFlow, time)
                        draw(&ctx, L.loadPath, loadFlow, time)
                        draw(&ctx, L.batteryPath, batteryFlow, time)
                        let j = L.junction
                        ctx.fill(Path(ellipseIn: CGRect(x: j.x - 4, y: j.y - 4, width: 8, height: 8)),
                                 with: .color(gridOn ? Theme.good : .primary.opacity(0.3)))
                    }
                }

                pill(gridFlow).position(L.gridLabel)
                pill(loadFlow).position(L.loadLabel)
                pill(batteryFlow).position(L.batteryLabel)

                tile("bolt.fill", dim: !gridOn, ring: gridOn ? Theme.good : Theme.critical).position(L.grid)
                labels("Мережа", gridOn ? (live.voltage.map { "\(Int($0)) В" } ?? "є") : "немає",
                       tint: gridOn ? nil : Theme.critical).position(L.below(L.grid))

                tile("stove.fill", dim: !gridOn).position(L.nonReserve)
                labels("Плита, кондиц.", gridOn ? "лише від мережі" : "не працюють", tint: gridOn ? nil : Theme.critical).position(L.below(L.nonReserve))

                tile(Fmt.batterySymbol(live.soc), dim: live.soc == nil,
                     ring: live.soc == nil ? nil : Theme.soc(live.soc)).position(L.battery)
                labels(live.soc.map { "\(Int($0))%" } ?? "—", "Батарея", big: true).position(L.below(L.battery))

                tile("house.fill", dim: !gridOn && live.soc == nil).position(L.flat)
                labels("Резерв", live.today?.consumptionKwh.map { "\(Fmt.number($0)) кВт·год сьогодні" } ?? "світло, розетки")
                    .position(L.below(L.flat))

                tile("rectangle.portrait.inset.filled", dim: false, ring: Theme.series, size: 60).position(L.inverter)
                labels("Інвертор", switching ? "перевіряє мережу" : gridOn ? "мережа напряму" : "від батареї",
                       tint: switching ? Theme.warning : nil).position(L.below(L.inverter, half: 30))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [gridOn ? "Мережа є, \(Int(gp)) ват" : "Мережі немає"]
        if let soc = live.soc { parts.append("батарея \(Int(soc)) відсотків, \(Int(abs(batteryW))) ват") }
        parts.append("резервні лінії \(Int(load)) ват")
        return parts.joined(separator: ", ")
    }

    // MARK: drawing

    private func draw(_ ctx: inout GraphicsContext, _ path: Path, _ f: Flow, _ time: Double) {
        switch f.kind {
        case .dead:
            ctx.stroke(path, with: .color(.primary.opacity(0.14)),
                       style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 5]))
        case .powered:
            ctx.stroke(path, with: .color(.primary.opacity(0.22)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        case .moving:
            // thicker with power: 2 pt at idle, 6 pt at 3 kW and above
            let width = 2 + min(f.watts / 3000, 1) * 4
            ctx.stroke(path, with: .color(f.color.opacity(0.28)), style: StrokeStyle(lineWidth: width, lineCap: .round))
            // and faster: one trip every 3 s at a trickle, every 0.8 s at 2 kW
            let period = max(0.8, 3 - f.watts / 900)
            for k in 0..<3 {
                var p = (time / period + Double(k) / 3).truncatingRemainder(dividingBy: 1)
                if !f.forward { p = 1 - p }
                let tail = 0.16
                let from = f.forward ? max(0, p - tail) : p, to = f.forward ? p : min(1, p + tail)
                ctx.stroke(path.trimmedPath(from: from, to: to), with: .color(f.color.opacity(0.85)),
                           style: StrokeStyle(lineWidth: width, lineCap: .round))
                let head = path.trimmedPath(from: f.forward ? max(0, p - 0.001) : p, to: f.forward ? p : min(1, p + 0.001))
                if let pt = head.currentPoint {
                    let r = width / 2 + 2
                    ctx.fill(Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: 2 * r, height: 2 * r)), with: .color(f.color))
                }
            }
        }
    }

    @ViewBuilder private func pill(_ f: Flow) -> some View {
        if f.kind == .moving {
            Text("\(Int(f.watts.rounded())) Вт")
                .font(.caption.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(.background.opacity(0.85), in: Capsule())
                .overlay(Capsule().strokeBorder(f.color.opacity(0.5), lineWidth: 1))
                .fixedSize()
        }
    }

    private func tile(_ symbol: String, dim: Bool, ring: Color? = nil, size: CGFloat = 52) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.37, weight: .semibold))
            .foregroundStyle(dim ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
            .frame(width: size, height: size)
            .modifier(GlassTile(stroke: ring))
    }

    private func labels(_ title: String, _ sub: String, tint: Color? = nil, big: Bool = false) -> some View {
        VStack(spacing: 1) {
            Text(title).font(big ? .display(17) : .caption.weight(.semibold)).monospacedDigit()
            Text(sub).font(.caption2).foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
        }
        .lineLimit(1).minimumScaleFactor(0.75)
        .frame(width: 108)
    }
}

/// Positions and connector paths, all derived from the available size.
private struct Layout {
    let size: CGSize
    private let half: CGFloat = 26          // half a node tile
    private let invHalf: CGFloat = 30

    var grid: CGPoint { CGPoint(x: size.width * 0.15, y: size.height * 0.17) }
    var nonReserve: CGPoint { CGPoint(x: size.width * 0.85, y: size.height * 0.17) }
    var junction: CGPoint { CGPoint(x: size.width * 0.5, y: grid.y) }
    var inverter: CGPoint { CGPoint(x: size.width * 0.5, y: size.height * 0.62) }
    var battery: CGPoint { CGPoint(x: size.width * 0.15, y: inverter.y) }
    var flat: CGPoint { CGPoint(x: size.width * 0.85, y: inverter.y) }

    func below(_ p: CGPoint, half h: CGFloat = 26) -> CGPoint { CGPoint(x: p.x, y: p.y + h + 20) }

    /// grid → junction → down into the inverter's grid port.
    var gridPath: Path {
        var p = Path()
        p.move(to: CGPoint(x: grid.x + half, y: grid.y))
        p.addLine(to: junction)
        p.addLine(to: CGPoint(x: junction.x, y: inverter.y - invHalf))
        return p
    }
    /// junction → the circuits that bypass the inverter.
    var nonReservePath: Path {
        var p = Path()
        p.move(to: junction)
        p.addLine(to: CGPoint(x: nonReserve.x - half, y: nonReserve.y))
        return p
    }
    /// inverter → reserve circuits.
    var loadPath: Path {
        var p = Path()
        p.move(to: CGPoint(x: inverter.x + invHalf, y: inverter.y))
        p.addLine(to: CGPoint(x: flat.x - half, y: flat.y))
        return p
    }
    /// battery → inverter (forward = discharge).
    var batteryPath: Path {
        var p = Path()
        p.move(to: CGPoint(x: battery.x + half, y: battery.y))
        p.addLine(to: CGPoint(x: inverter.x - invHalf, y: inverter.y))
        return p
    }

    var gridLabel: CGPoint { CGPoint(x: (grid.x + half + junction.x) / 2, y: grid.y - 17) }
    var loadLabel: CGPoint { CGPoint(x: (inverter.x + invHalf + flat.x - half) / 2, y: inverter.y - 17) }
    var batteryLabel: CGPoint { CGPoint(x: (battery.x + half + inverter.x - invHalf) / 2, y: inverter.y - 17) }
}

/// Rounded-square glass tile used for the diagram's nodes.
private struct GlassTile: ViewModifier {
    var stroke: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Group {
            if #available(iOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
            }
        }
        .overlay(shape.strokeBorder(stroke ?? .clear, lineWidth: 1.5))
        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
    }
}
