import LedgerCore
import SwiftUI

/// Both charts have five base-currency ticks. Only the tooltip formats the display currency.
struct StatsPlot {
    let bounds: CGRect
    let step: Double
    let points: [CGPoint]
    let barWidth: CGFloat
    let band: CGFloat
    let chart: StatsChart

    static func tickStep(maximum: Double) -> Double {
        guard maximum > 0 else { return 1 }
        let rough = maximum / 4
        let exponent = floor(log10(rough))
        let unit = exponent == 0 ? 1.0 : pow(10.0, exponent) * 0.5
        return ceil(rough / unit) * unit
    }

    init(values: [Decimal], chart: StatsChart, size: CGSize) {
        let rect = CGRect(x: 40, y: 10, width: max(1, size.width - 40), height: max(1, size.height - 40))
        let numbers = values.map { NSDecimalNumber(decimal: $0).doubleValue }
        let stride = rect.width / CGFloat(max(1, numbers.count - (chart == .bar ? 0 : 1)))
        let tick = Self.tickStep(maximum: numbers.max() ?? 0)
        self.chart = chart
        bounds = rect
        band = stride
        step = tick
        barWidth = min(40, stride * 0.8)
        points = numbers.enumerated().map { index, amount in
            let x = rect.minX + stride * (CGFloat(index) + (chart == .bar ? 0.5 : 0))
            let y = rect.maxY - rect.height * CGFloat(amount / (4 * tick))
            return CGPoint(x: x, y: y)
        }
    }

    func nearest(to position: CGPoint) -> Int? {
        guard !points.isEmpty, position.x >= bounds.minX, position.x <= bounds.maxX,
            position.y >= bounds.minY, position.y <= bounds.maxY
        else { return nil }
        let index = (position.x - bounds.minX) / band
        return min(points.count - 1, Int(chart == .bar ? floor(index) : index.rounded()))
    }

    func visibleLabels(minimumWidth: CGFloat) -> [Int] {
        // Preserve the final tick, then walk backwards, omitting overlapping labels.
        let skip = max(1, Int(ceil(minimumWidth / band)))
        return Array(stride(from: points.count - 1, through: 0, by: -skip).reversed())
    }

    /// Cubic Hermite interpolation with slope limiting, as in a monotone X line.
    /// A flat or reversing run gets a horizontal tangent at the turn.
    func curve() -> Path {
        var path = Path()
        guard let first = points.first, points.count >= 2 else { return path }
        path.move(to: first)
        let differences = zip(points, points.dropFirst()).map { pair in pair.1.y - pair.0.y }
        var tangents = [CGFloat](repeating: 0, count: points.count)
        for index in 1..<(points.count - 1) {
            let a = differences[index - 1]
            let b = differences[index]
            if a * b > 0 {
                let limit = min(2 * abs(a), 2 * abs(b), abs((a + b) / 2))
                tangents[index] = a < 0 ? -limit : limit
            }
        }
        let last = points.count - 1
        if last == 1 {
            tangents = [differences[0], differences[0]]
        } else {
            tangents[0] = (3 * differences[0] - tangents[1]) / 2
            tangents[last] = (3 * differences[last - 1] - tangents[last - 1]) / 2
        }
        for index in 1...last {
            let a = points[index - 1]
            let b = points[index]
            let first = CGPoint(x: a.x + band / 3, y: a.y + tangents[index - 1] / 3)
            let second = CGPoint(x: b.x - band / 3, y: b.y - tangents[index] / 3)
            path.addCurve(to: b, control1: first, control2: second)
        }
        return path
    }
}

struct StatsSeriesChart: View {
    let series: [StatsBucket]
    let chart: StatsChart
    let type: LedgerEntryType
    let label: String
    let money: LedgerMoney
    @State private var focus: Int?
    private var color: Color { type == .income ? Color(0x34C759) : Color(0xFF3B30) }

    var body: some View {
        GeometryReader { geometry in
            let values = series.map { $0.amount(type) }
            let plot = StatsPlot(values: values, chart: chart, size: geometry.size)
            ZStack(alignment: .topLeading) {
                axes(plot)
                if let focus, plot.points.indices.contains(focus) {
                    let point = plot.points[focus]
                    if chart == .bar {
                        Rectangle().fill(.black.opacity(0.05))
                            .frame(width: plot.band, height: plot.bounds.height)
                            .position(x: point.x, y: plot.bounds.midY)
                    } else {
                        Color(0xcccccc).frame(width: 1, height: plot.bounds.height)
                            .position(x: point.x, y: plot.bounds.midY)
                    }
                }
                if chart == .bar {
                    ForEach(plot.points.indices, id: \.self) { index in
                        let point = plot.points[index]
                        let height = max(0, plot.bounds.maxY - point.y)
                        UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                            .fill(color).frame(width: plot.barWidth, height: height)
                            .position(x: point.x, y: point.y + height / 2)
                    }
                } else {
                    plot.curve().stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                }
                if let focus, plot.points.indices.contains(focus) {
                    let point = plot.points[focus]
                    if chart == .line {
                        Circle().fill(color).overlay(Circle().strokeBorder(.white, lineWidth: 2))
                            .frame(width: 10, height: 10).position(point)
                    }
                    StatsTooltip(
                        label: series[focus].label, name: label, amount: money(values[focus]),
                        color: color, anchor: point, bounds: geometry.size)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onTapGesture { point in focus = plot.nearest(to: point) }
            .onContinuousHover { event in
                switch event {
                case .active(let point): focus = plot.nearest(to: point)
                case .ended: focus = nil
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 8).onChanged { event in
                    if abs(event.translation.width) > abs(event.translation.height) {
                        focus = plot.nearest(to: event.location)
                    } else {
                        focus = nil
                    }
                }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label + chart.label)
            .accessibilityValue(accessibleValue)
            .accessibilityAdjustableAction { direction in
                guard !series.isEmpty else { return }
                let delta = direction == .increment ? 1 : -1
                focus = min(max(0, (focus ?? 0) + delta), series.count - 1)
            }
        }
    }

    private var accessibleValue: String {
        let index = focus ?? 0
        guard series.indices.contains(index) else { return "暂无数据" }
        let item = series[index]
        return item.id + " " + money(item.amount(type))
    }

    private func axes(_ plot: StatsPlot) -> some View {
        let bounds = plot.bounds
        let monthly = series.first?.label.hasSuffix("月") == true
        return ZStack(alignment: .topLeading) {
            ForEach(0...4, id: \.self) { i in
                let y = bounds.maxY - CGFloat(i) * bounds.height / 4
                Path { line in
                    line.move(to: CGPoint(x: bounds.minX, y: y))
                    line.addLine(to: CGPoint(x: bounds.maxX, y: y))
                }.stroke(Color.border, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                Text(verbatim: String(format: "%.10g", Double(i) * plot.step))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(width: 34, alignment: .trailing)
                    .position(x: 15, y: y)
            }
            ForEach(plot.visibleLabels(minimumWidth: monthly ? 25 : 16), id: \.self) { index in
                Text(series[index].label).fixedSize()
                    .position(x: min(bounds.maxX - (monthly ? 11 : 6), plot.points[index].x), y: bounds.maxY + 13)
            }
        }.font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
    }
}
