import LedgerCore
import SwiftUI

struct StatisticsView: View {
    let model: LedgerHomeModel
    let book: HomeBook
    let report: StatsProjection
    let safe: EdgeInsets
    @State private var menu = false
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var animate: Bool { model.settings["enableAnimations"]?.flag == true && !reduceMotion }
    private var accent: Color { Color(uiColor: model.tint) }

    var body: some View {
        GeometryReader { viewport in
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ScrollView {
                        VStack(spacing: 0) {
                            LedgerPeriodPicker(model: model, title: report.title, feedback: false)
                                .padding(.bottom, 16)
                            LedgerSummaryCards(
                                book: book, income: report.income, expense: report.expense,
                                thirdLabel: "结余", third: report.balance, thirdColor: accent
                            )
                            .padding(.bottom, 24)
                            StatsChartCard(model: model, book: book, report: report)
                                .padding(.bottom, 24)
                            if report.count > 0 { StatsMetrics(book: book, report: report) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, safe.top + 72)
                        .padding(.bottom, safe.bottom + 96)
                    }.scrollIndicators(.hidden)
                    if menu {
                        Color.clear.contentShape(Rectangle()).onTapGesture { menu = false }
                    }
                    HomeHeader(
                        model: model, selection: .constant(HomeSelection()), book: book,
                        menu: $menu, top: safe.top, width: viewport.size.width, statistics: true)
                }
                .allowsHitTesting(model.stats.detail == nil)
                .accessibilityHidden(model.stats.detail != nil)
                if let target = model.stats.detail {
                    StatsBreakdownView(
                        model: model, book: book, periodTitle: report.title,
                        target: target, detail: report.detail(target), safe: safe
                    )
                    .transition(animate ? .move(edge: .bottom) : .identity)
                    .zIndex(1)
                }
            }
            .animation(animate ? .easeOut(duration: 0.3) : nil, value: model.stats.detail != nil)
            .offset(y: appeared ? 0 : viewport.size.height)
        }
        .onAppear { withAnimation(animate ? .easeOut(duration: 0.3) : nil) { appeared = true } }
    }
}

private struct StatsChartCard: View {
    let model: LedgerHomeModel
    let book: HomeBook
    let report: StatsProjection
    private var state: StatsSelection { model.stats }
    private var accent: Color { Color(uiColor: model.tint) }
    private var label: String { state.type == .expense ? book.expenseLabel : book.incomeLabel }
    private var chartTitle: String {
        let prefix = state.chart == .pie ? label : book.incomeLabel + book.expenseLabel
        return prefix + state.chart.label
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        VStack(spacing: 16) {
            HStack {
                Text(chartTitle).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk)
                Spacer()
                strip {
                    ForEach(StatsChart.allCases, id: \.rawValue) { chart in
                        let selected = state.chart == chart
                        Button {
                            model.stats.chart = chart
                        } label: {
                            LedgerIcon(chart.rawValue, 16)
                                .foregroundStyle(selected ? accent : .secondaryInk)
                                .frame(width: 28, height: 28)
                                .background { if selected { active } }
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(chart.label)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            HStack(spacing: 0) {
                strip {
                    choice(book.expenseLabel, state.type == .expense, 16) { model.stats.type = .expense }
                    choice(book.incomeLabel, state.type == .income, 16) { model.stats.type = .income }
                }
                Spacer(minLength: 12)
                if state.chart == .pie {
                    strip {
                        choice("按分类", state.grouping == .category, 12) { model.stats.grouping = .category }
                        choice("按分组", state.grouping == .group, 12) { model.stats.grouping = .group }
                    }
                }
            }
            if state.chart == .pie {
                let items = report.slices(state.type, state.grouping)
                let total = state.type == .expense ? report.expense : report.income
                StatsDonut(items: items, total: total, money: book.money) { index in
                    model.stats.open(items[index], at: index)
                }
                .frame(height: 288)
                .id(chartIdentity)
                VStack(spacing: 6) {
                    if items.isEmpty {
                        Text("暂无数据").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                            .frame(height: 16).padding(.vertical, 16)
                    }
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        legend(item, index: index, total: total)
                    }
                }
            } else {
                StatsSeriesChart(
                    series: report.series, chart: state.chart, type: state.type, label: label, money: book.money
                )
                .frame(height: 256)
                .id(chartIdentity)
            }
        }
        .padding(21)
        .background(Color.card, in: shape)
        .overlay(shape.strokeBorder(Color.border)).smallShadow()
    }

    private var chartIdentity: String {
        [book.id, report.title, state.type.rawValue, state.grouping.rawValue, state.chart.rawValue].joined(
            separator: "/")
    }

    private var active: some View {
        RoundedRectangle(cornerRadius: 6).fill(Color.active).smallShadow()
    }

    private func strip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0, content: content).padding(2).background(
            Color.disc, in: RoundedRectangle(cornerRadius: 8))
    }

    private func choice(_ title: String, _ selected: Bool, _ inset: CGFloat, action: @escaping () -> Void)
        -> some View
    {
        Button(action: action) {
            Text(title).lineLimit(1).minimumScaleFactor(0.8)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Color.ink : .secondaryInk)
                .frame(height: 24).padding(.horizontal, inset)
                .background { if selected { active } }
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func legend(_ item: StatsSlice, index: Int, total: Decimal) -> some View {
        Button {
            model.stats.open(item, at: index)
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Circle().fill(StatsPalette.color(index)).frame(width: 10, height: 10)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        Text("\(item.rows.count) 笔记录").font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Text("\(item.percent(of:total))%").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    Text(verbatim: book.money(item.amount)).monospacedDigit()
                        .font(.system(size: 14, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                    LedgerIcon("ChevronRight", 16).foregroundStyle(Color.secondaryInk)
                }.layoutPriority(1)
            }
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .contentShape(Rectangle())
        }.buttonStyle(StatsRowStyle(radius: 16))
    }
}

struct StatsRowStyle: ButtonStyle {
    let radius: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            if configuration.isPressed {
                RoundedRectangle(cornerRadius: radius).fill(Color.pair(0xf9fafb, 0x27272a))
            }
        }
    }
}
