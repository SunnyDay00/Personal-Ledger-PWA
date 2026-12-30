"""Compare statistics source contracts and recompute fixture expectations without compiling Swift."""
import json
import re
import unittest
from collections import defaultdict
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path

package = Path(__file__).resolve().parents[1]
root = package.parents[1]
ui = package / "Sources/LedgerUI"
stats = ui / "Statistics"
tests = package / "Tests/LedgerUITests"
old = (root / "components/StatsView.tsx").read_text()
detail_ref = (root / "components/StatsBreakdownDetailView.tsx").read_text()
view = (stats / "StatisticsView.swift").read_text()
data = (stats / "StatsProjection.swift").read_text()
detail = (stats / "StatsBreakdownView.swift").read_text()
metrics = (stats / "StatsMetrics.swift").read_text()
ring = (stats / "StatsDonut.swift").read_text()
series = (stats / "StatsSeriesChart.swift").read_text()
fixture = json.loads((tests / "Resources/HomeReview.json").read_text(), parse_float=Decimal)


class StatisticsChecks(unittest.TestCase):
    def test_tab_and_screen_order(self):
        shell = (ui / "LedgerShell.swift").read_text()
        header = (ui / "HomeHeader.swift").read_text()
        self.assertIn("StatisticsView(", shell)
        self.assertNotIn("page(.statistics)", shell)
        self.assertIn('Text("统计")', header)
        self.assertIn("max-w-[100px]", old)
        self.assertIn("min(100,", header)
        for source, parts in [
            (old, ["Date Controls", "Summary Cards", "Chart Section", "Advanced Stats Grid", "Extreme Stats"]),
            (view, ["LedgerPeriodPicker(", "LedgerSummaryCards(", "StatsChartCard(", "StatsMetrics("]),
        ]:
            order = [source.index(part) for part in parts]
            self.assertEqual(order, sorted(order))
        self.assertIn("safe.top + 72", view)
        self.assertIn("safe.bottom + 96", view)
        self.assertIn('thirdLabel: "结余", third: report.balance', view)
        self.assertIn("balance: res.income - res.expense", old)
        self.assertIn("var balance: Decimal { income - expense }", data)
        self.assertNotRegex(view + detail + data + metrics + ring + series,
                            r"WKWebView|URLSession|Capacitor|CloudKit|https?://|review-icon")

    def test_original_palette_assets_and_dimensions(self):
        colors = re.findall(r"'#([A-F0-9]{6})'", old.split("const COLORS = ")[1].split(";")[0])
        self.assertEqual(len(colors), 10)
        self.assertEqual(colors, re.findall("0x([A-F0-9]{6})", ring.split("static func color")[0]))
        icons = json.loads((ui / "Resources/Lucide.json").read_text())
        used = set(re.findall(r'(?:<Icon name|icon)="(\w+)"', old + detail_ref))
        self.assertFalse(used - icons.keys())
        for icon in used:
            self.assertIn('"' + icon + '"', view + data + detail + metrics + (ui / "HomeHeader.swift").read_text()
                          + (ui / "HomeView.swift").read_text())
        for name, number in [("innerRadius", 58), ("outerRadius", 78), ("paddingAngle", 5)]:
            self.assertIn(f"{name}={{{number}}}", old)
            self.assertRegex(ring, rf"{name}: \w+ = {number}\b")
        self.assertIn("h-[18rem]", old)
        self.assertIn(".frame(height: 288)", view)
        self.assertIn("h-64", old)
        self.assertIn(".frame(height: 256)", view)
        self.assertIn("maxBarSize={40}", old)
        self.assertIn("min(40,", series)
        self.assertIn('strokeDasharray="3 3"', old)
        self.assertIn("dash: [3, 3]", series)
        self.assertIn('type="monotone"', old)
        self.assertIn("path.addCurve(", series)

    def test_chart_controls_and_slices(self):
        for label in ("按分类", "按分组", "占比", "对比", "走势", "暂无数据", "笔记录"):
            self.assertIn(label, old)
            self.assertIn(label, view + data)
        for mode in ("pie", "expense", "category"):
            self.assertIn(f"('{mode}')", old)
            self.assertIn(" = ." + mode, data)
        self.assertEqual(view.count("model.stats.open("), 2)
        self.assertIn("owners[id] == nil", data)
        self.assertNotIn("categoryGroupVisibility", data)
        self.assertIn("unknown:", data)
        self.assertIn("__ungrouped__", data)
        self.assertIn("sorted { $0.amount > $1.amount }", data)
        self.assertIn("StatsTooltip(", ring)
        self.assertIn("StatsTooltip(", series)
        self.assertIn("series.map { $0.amount(type) }", series)

    def test_metrics_and_period_rules(self):
        for label in ("日均利润", "日均收益率", "已实现利润 / 成本", "最频分类", "平均交易额",
                      "笔均金额", "极值统计", "单笔最高利润", "利润最高"):
            self.assertIn(label, old)
            self.assertIn(label, metrics)
        self.assertIn("(totalExp + totalInc) / filteredData.length", old)
        self.assertIn("(income + expense) / Decimal(count)", data)
        self.assertIn("Math.ceil((end.getTime() - start.getTime()) / msPerDay)", old)
        self.assertIn("range.upperBound - 1 - range.lowerBound", data)
        self.assertIn("cost > 0 ? profit / cost * 100 : 0", data)
        self.assertIn("let rows = timeline.periodRows", data)
        self.assertIn("book.realized[row.recordID]", data)
        self.assertIn("book.details[row.recordID]?.profit", data)
        self.assertIn("if report.count > 0", view)

    def test_detail_actions_and_jump(self):
        for text in ("明细", "记录数", "下暂无记录", "手续费", "未知分类", "今天"):
            self.assertIn(text, detail_ref)
            self.assertIn(text, detail)
        self.assertIn("}, 450)", detail_ref)
        self.assertIn("minimumDuration: 0.45", detail)
        self.assertIn("hold.exclusively(before: TapGesture())", detail)
        self.assertIn("case .first: model.openTransactionOnHome(row)", detail)
        self.assertIn("case .second: edit()", detail)
        self.assertIn("model.overlay = .edit(row)", detail)
        self.assertIn("model.overlay = .images(text.images)", detail)
        self.assertLess(detail.index("hold.exclusively"), detail.index(".overlayPreferenceValue(ImagePosition.self)"))
        model = (ui / "LedgerHomeModel.swift").read_text().split("public func openTransactionOnHome")[1].split("func consumeJump")[0]
        for text in ("switchBook(id)", "Date(ms: ms)", "jumpID = row.recordID", "jumpToken = UUID()"):
            self.assertIn(text, model)
        home = (ui / "HomeView.swift").read_text()
        self.assertIn("scrollTo(target, anchor: .center)", home)
        self.assertIn("milliseconds(2200)", home)

    def test_review_month(self):
        rows = [r for r in fixture["transactions"] if not r["isDeleted"] and r["ledgerId"] == "life"]
        self.assertTrue(all(datetime.fromtimestamp(r["date"] / 1000, timezone.utc).month == 10 for r in rows))
        categories = defaultdict(Decimal)
        for row in rows:
            if row["type"] == "expense":
                categories[row["categoryId"]] += row["amount"]
        self.assertEqual(sorted(categories, key=categories.get, reverse=True), ["bus", "food"])
        group = fixture["categoryGroups"][0]
        total = sum(categories[c] for c in group["categoryIds"])
        self.assertEqual(total, 30)
        self.assertEqual([round(categories[c] / total * 100) for c in ["bus", "food"]], [58, 42])
        income = sum(r["amount"] for r in rows if r["type"] == "income")
        self.assertEqual(income - total, 70)
        self.assertEqual(((income + total) / len(rows)).quantize(Decimal("0.01")), Decimal("43.33"))

    def test_review_trading_cashflow_vs_profit(self):
        rows = {r["id"]:r for r in fixture["transactions"] if r["ledgerId"] == "trade"}
        sale, buy = rows["sale"], rows["buy"]
        cost = Decimal(buy["amount"]) / buy["tradeQuantity"] * sale["tradeQuantity"]
        profit = sale["amount"] - cost
        self.assertEqual(sale["amount"] - buy["amount"], Decimal("-74.60"))
        self.assertEqual(cost, 101)
        self.assertEqual(profit, Decimal("26.40"))
        self.assertEqual((profit / cost * 100).quantize(Decimal(".01")), Decimal("26.14"))
        self.assertIn("trade.balance, -Decimal(746) / 10", (tests / "HomeReview.swift").read_text())


if __name__ == "__main__":
    unittest.main(verbosity=2)
