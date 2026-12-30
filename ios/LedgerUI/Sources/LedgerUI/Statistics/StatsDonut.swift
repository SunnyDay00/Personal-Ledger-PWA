import LedgerCore
import SwiftUI

enum StatsPalette {
    static let colors = [
        0x007AFF, 0xFF9500, 0x34C759, 0xAF52DE, 0xFF2D55,
        0x5856D6, 0x5AC8FA, 0xFFCC00, 0xFF3B30, 0x4CD964,
    ]
    static func color(_ index: Int) -> Color { Color(colors[index % colors.count]) }
}

struct StatsSector: Shape, Identifiable {
    static let innerRadius: CGFloat = 58
    static let outerRadius: CGFloat = 78
    static let paddingAngle: Double = 5
    let id: Int
    let start: Double
    let end: Double

    static func sectors(_ items: [StatsSlice], total: Decimal) -> [Self] {
        let count = items.filter { $0.amount > 0 }.count
        guard total > 0, count > 0 else { return [] }
        // The source library also reserves the closing gap with a single slice.
        // Avoid a nonpositive arc sweep for imported ledgers with 72+ categories.
        let gap = Double(count) * paddingAngle < 360 ? paddingAngle : 0
        let sweep = 360 - Double(count) * gap
        var next = 0.0
        return items.enumerated().compactMap { index, item in
            guard item.amount > 0 else { return nil }
            let width = sweep * NSDecimalNumber(decimal: item.amount / total).doubleValue
            let arc = Self(id: index, start: next, end: next + width)
            next = arc.end + gap
            return arc
        }
    }

    nonisolated func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var arc = Path()
        arc.addArc(
            center: center, radius: Self.outerRadius, startAngle: .degrees(-end), endAngle: .degrees(-start),
            clockwise: false)
        arc.addArc(
            center: center, radius: Self.innerRadius, startAngle: .degrees(-start), endAngle: .degrees(-end),
            clockwise: true)
        arc.closeSubpath()
        return arc
    }

    func midpoint(in size: CGSize) -> CGPoint {
        let angle = (start + end) * Double.pi / 360
        let radius = (Self.innerRadius + Self.outerRadius) / 2
        return CGPoint(
            x: size.width / 2 + radius * CGFloat(cos(angle)), y: size.height / 2 - radius * CGFloat(sin(angle)))
    }
}

struct StatsDonut: View {
    let items: [StatsSlice]
    let total: Decimal
    let money: LedgerMoney
    let open: (Int) -> Void
    @State private var focus: Int?

    var body: some View {
        let arcs = StatsSector.sectors(items, total: total)
        GeometryReader { frame in
            ZStack {
                Color.clear.contentShape(Rectangle()).onTapGesture { focus = nil }
                ForEach(arcs) { sector in
                    let index = sector.id
                    let item = items[index]
                    sector.fill(StatsPalette.color(index))
                        .contentShape(sector)
                        .gesture(
                            LongPressGesture(minimumDuration: 0.35).exclusively(before: TapGesture())
                                .onEnded { result in
                                    switch result {
                                    case .first: focus = index
                                    case .second:
                                        focus = nil
                                        open(index)
                                    }
                                }
                        )
                        .onHover { inside in
                            if inside { focus = index } else if focus == index { focus = nil }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(item.name)
                        .accessibilityValue(money(item.amount))
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { open(index) }
                }
                if let focus, let arc = arcs.first(where: { $0.id == focus }) {
                    StatsTooltip(
                        label: nil, name: items[focus].name, amount: money(items[focus].amount),
                        color: StatsPalette.color(focus), anchor: arc.midpoint(in: frame.size), bounds: frame.size)
                }
            }
        }
    }
}

struct StatsTooltip: View {
    let label: String?
    let name: String
    let amount: String
    let color: Color
    let anchor: CGPoint
    let bounds: CGSize
    @State private var size = CGSize(width: 120, height: 62)

    private var center: CGPoint {
        let x = anchor.x + size.width + 10 > bounds.width ? anchor.x - size.width - 10 : anchor.x + 10
        let y = anchor.y + size.height + 10 > bounds.height ? anchor.y - size.height - 10 : anchor.y + 10
        return CGPoint(
            x: max(0, min(x, bounds.width - size.width)) + size.width / 2,
            y: max(0, min(y, bounds.height - size.height)) + size.height / 2)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        VStack(alignment: .leading, spacing: 6) {
            if let label {
                Text(label).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
            }
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 8, height: 8)
                    Text(name).lineLimit(1).opacity(0.9)
                }
                Text(verbatim: amount).fontWeight(.semibold).monospacedDigit().lineLimit(1)
                    .minimumScaleFactor(0.7).layoutPriority(1)
            }
            .font(.system(size: 14)).foregroundStyle(Color.ink)
        }
        .padding(12).frame(minWidth: min(120, bounds.width), maxWidth: bounds.width, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .background(Color.panel.opacity(0.9), in: shape)
        .background(.ultraThinMaterial, in: shape)
        .overlay(shape.strokeBorder(Color.pair(0xf3f4f6, 0x3f3f46)))
        .shadow(color: .black.opacity(0.12), radius: 13, y: 10)
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            size = $0
        }
        .position(center)
        .allowsHitTesting(false)
    }
}
