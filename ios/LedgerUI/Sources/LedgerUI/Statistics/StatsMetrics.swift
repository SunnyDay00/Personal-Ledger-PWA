import LedgerCore
import SwiftUI

struct StatsMetrics: View {
    let book: HomeBook
    let report: StatsProjection
    @Environment(\.colorScheme) private var scheme
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: 2)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: columns, spacing: 12) {
                tile(
                    "日均" + book.expenseLabel, "TrendingDown", .orange, book.money(report.expense / report.days),
                    "本周期内平均")
                tile(
                    "日均" + book.incomeLabel, "TrendingUp", .green, book.money(report.income / report.days),
                    "本周期内平均")
                if book.trading {
                    tile(
                        "日均利润", "LineChart", .sign(report.profit), book.money(report.profit / report.days),
                        "已实现利润平均")
                    tile(
                        "日均收益率", "PieChart", .sign(report.yieldPercent),
                        LedgerMoney.format(report.yieldPercent, code: nil) + "%", "已实现利润 / 成本")
                }
                tile("最频分类", "Tag", .purple, report.mostFrequent)
                tile("平均交易额", "CreditCard", .blue, book.money(report.average), "笔均金额")
            }.padding(.bottom, 24)
            Text("极值统计").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondaryInk)
                .frame(height: 16).padding(.horizontal, 8).padding(.bottom, 16)
            LazyVGrid(columns: columns, spacing: 12) {
                peak("单笔最高" + book.expenseLabel, "ArrowDownCircle", .red, report.largestExpense)
                peak("单笔最高" + book.incomeLabel, "ArrowUpCircle", .green, report.largestIncome)
                if book.trading {
                    peak("单笔最高利润", "LineChart", .sign(report.largestProfit?.amount ?? 0), report.largestProfit)
                    peak(
                        "利润最高" + report.periodUnit, "Calendar", .sign(report.highestProfitPeriod?.amount ?? 0),
                        report.highestProfitPeriod)
                }
                peak(
                    book.expenseLabel + "最高" + report.periodUnit, "Calendar", .orange, report.highestExpensePeriod)
                peak(book.incomeLabel + "最高" + report.periodUnit, "Wallet", .blue, report.highestIncomePeriod)
            }
        }
    }

    private func peak(_ title: String, _ icon: String, _ tint: MetricTint, _ peak: StatsPeak?) -> some View {
        tile(title, icon, tint, peak.map { book.money($0.amount) } ?? "-", peak?.description)
    }

    private func tile(
        _ title: String, _ icon: String, _ tint: MetricTint, _ value: String, _ caption: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                LedgerIcon(icon, 14).foregroundStyle(tint.foreground)
                    .frame(width: 24, height: 24).background(
                        tint.background.opacity(scheme == .dark ? 0.1 : 1), in: Circle())
                Text(title).font(.system(size: 10)).foregroundStyle(Color.secondaryInk)
            }.padding(.bottom, 8)
            Text(verbatim: value).font(.system(size: 14, weight: .bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(height: 20).padding(.bottom, 2)
            if let caption {
                Text(caption).font(.system(size: 10)).lineLimit(1)
                    .frame(height: 15).foregroundStyle(Color.secondaryInk)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12).originalCard()
    }
}

private enum MetricTint {
    case orange, green, red, blue, purple
    static func sign(_ amount: Decimal) -> Self { amount < 0 ? .red : .green }

    var foreground: Color {
        switch self {
        case .orange: Color(0xf97316)
        case .green: .positive
        case .red: .negative
        case .blue: Color(0x3b82f6)
        case .purple: Color(0xa855f7)
        }
    }

    var background: Color {
        // Tailwind 50 in light mode and the 900 color at 10% over zinc-900 in dark mode.
        switch self {
        case .orange: .pair(0xfff7ed, 0x7c2d12)
        case .green: .pair(0xf0fdf4, 0x14532d)
        case .red: .pair(0xfef2f2, 0x7f1d1d)
        case .blue: .pair(0xeff6ff, 0x1e3a8a)
        case .purple: .pair(0xfaf5ff, 0x581c87)
        }
    }
}
