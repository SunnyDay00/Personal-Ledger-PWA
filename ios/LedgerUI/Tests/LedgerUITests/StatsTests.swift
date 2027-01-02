import Foundation
import LedgerCore
import SwiftUI
import Testing

@testable import LedgerUI

private let firstDay: Int64 = 1_704_067_200_000  // January 1, 2024 UTC
private let oneDay: Int64 = 86_400_000

private func transaction(
    _ id: String, _ category: String, _ amount: Decimal, day: Int64 = 0,
    income: Bool = false, created: Int64 = 0
) -> Fields {
    [
        "id": .string(id), "ledgerId": .string("book"), "type": .string(income ? "income" : "expense"),
        "categoryId": .string(category), "amount": .number(amount),
        "date": .number(Decimal(firstDay + day * oneDay)),
        "createdAt": .number(Decimal(created)),
    ]
}

private func sampleBook(_ rows: [Fields], trading: Bool = false) throws -> HomeBook {
    let book: Fields = ["id": .string("book"), "ledgerType": .string(trading ? "trading" : "accounting")]
    let categories: [Fields] = [
        ["id": .string("a"), "ledgerId": .string("book"), "name": .string("咖啡")],
        ["id": .string("b"), "ledgerId": .string("book"), "name": .string("早餐")],
        ["id": .string("c"), "ledgerId": .string("book"), "name": .string("工资")],
    ]
    let groups: [Fields] = [
        [
            "id": .string("g"), "name": .string("日常"), "ledgerId": .string("book"),
            "categoryIds": .array([.string("a"), .string("b")]),
        ],
        [
            "id": .string("later"), "name": .string("重复归属"), "ledgerId": .string("book"),
            "categoryIds": .array([.string("a")]),
        ],
    ]
    let input = HomeInput(
        books: [book], categories: categories, rows: rows, groups: groups,
        settings: ["categoryGroupVisibility": .object(["g": .bool(false)])])
    return try HomeBook(book, in: input)
}

private func snapshot(_ book: HomeBook, _ period: Period = .month, day: Int64 = 0, zone: TimeZone = .gmt) throws
    -> StatsProjection
{
    let query = HomeQuery(date: Date(ms: firstDay + day * oneDay), period: period, type: .income, amount: .largest)
    let timeline = try HomeProjection(book: book, query: query, zone: zone)
    return StatsProjection(book: book, timeline: timeline, period: period, zone: zone)
}

@Test func statsIgnoreHomeFiltersAndKeepUnknownCategories() throws {
    var removed = transaction("old", "a", 500)
    removed["isDeleted"] = .bool(true)
    var other = transaction("other", "a", 500)
    other["ledgerId"] = .string("other")
    let report = try snapshot(
        sampleBook([
            transaction("1", "a", 10), transaction("2", "a", 3), transaction("3", "b", 7, day: 1),
            transaction("4", "lost", 5), transaction("5", "c", 100, income: true),
            transaction("6", "a", 100, day: 7), removed, other,
        ]), .week)
    #expect(report.count == 5 && report.days == 7)
    #expect(report.income == 100 && report.expense == 25 && report.balance == 75)
    #expect(report.average == 25 && report.mostFrequent == "咖啡 (2次)")
    let expense = report.slices(.expense, .category)
    #expect(expense.map(\.id) == ["a", "b", "unknown:lost"])
    #expect(expense.map { $0.percent(of: report.expense) } == [52, 28, 20])
    let groups = report.slices(.expense, .group)
    #expect(groups.map(\.name) == ["日常", "未分组"])
    #expect(groups.map(\.amount) == [20, 5])
    #expect(report.series.map(\.expense) == [18, 7, 0, 0, 0, 0, 0])
    #expect(report.highestExpensePeriod?.description == "2024-01-01")
    #expect(report.largestExpense?.amount == 10)
    #expect(report.largestIncome?.amount == 100)
    #expect(report.slices(.income, .group).first?.id == StatsProjection.ungroupedID)
}

@Test func statsCalendarHolesAndDaylightSaving() throws {
    let book = try sampleBook([transaction("1", "a", 5, day: 59), transaction("2", "a", 7, day: 60)])
    let february = try snapshot(book, .month, day: 31)
    #expect(february.days == 29 && february.series.count == 29)
    #expect(february.series.last?.label == "29" && february.expense == 5)
    let year = try snapshot(book, .year)
    #expect(year.series.count == 12 && year.days == 366)
    #expect(year.series[1].expense == 5 && year.series[2].expense == 7)
    #expect(year.highestExpensePeriod?.description == "2024-03")
    let empty = try snapshot(book, .month)
    #expect(empty.days == 31 && empty.count == 0 && empty.series.count == 31)
    #expect(empty.slices(.expense, .group).isEmpty && empty.highestExpensePeriod == nil)
    let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let autumn = try snapshot(book, .month, day: 310, zone: pacific)
    #expect(autumn.series.count == 30 && autumn.days == 31)
}

@Test func statsDetailOrderingAndEditOutOfGroup() throws {
    let report = try snapshot(
        sampleBook([
            transaction("earlier", "a", 9, created: firstDay + 10),
            transaction("later", "b", 5, created: firstDay + 20),
            transaction("yesterday", "b", 8, day: 1),
        ]))
    var selection = StatsSelection()
    #expect(selection.chart == .pie && selection.type == .expense && selection.grouping == .category)
    selection.grouping = .group
    let slice = try #require(report.slices(.expense, .group).first)
    selection.open(slice, at: 0)
    let target = try #require(selection.detail)
    let detail = report.detail(target, zone: .gmt)
    #expect(detail.sections.map(\.expense) == [8, 14] && detail.total == 22 && detail.count == 3)
    #expect(detail.sections.last?.rows.map(\.recordID) == ["later", "earlier"])
    let changed = try snapshot(sampleBook([transaction("edited", "c", 1)]))
    #expect(changed.detail(target).sections.isEmpty && target.name == "日常")
}

@Test func statsSaleUsesEarlierBuyAndNegativePeak() throws {
    var buy = transaction("buy", "a", 202, day: -1)
    buy["tradeAction"] = .string("buy")
    buy["tradeQuantity"] = .number(2)
    buy["tradeGrossAmount"] = .number(200)
    buy["tradeFeeRate"] = .number(1)
    var sale = transaction("sale", "a", 97, day: 2, income: true)
    sale["tradeAction"] = .string("sell")
    sale["tradeQuantity"] = .number(1)
    sale["tradeAllocations"] = .array([.object(["buyTransactionId": .string("buy"), "quantity": .number(1)])])
    sale["tradeFeeAmount"] = .number(3)
    sale["note"] = .string("  订单  ")
    sale["createdAt"] = .number(Decimal(firstDay + 3_660_000))
    sale["attachments"] = .array([.string("one"), .string("two")])
    let book = try sampleBook([sale, buy], trading: true)
    let report = try snapshot(book)
    #expect(report.balance == 97 && report.cost == 101 && report.profit == -4)
    #expect(report.largestProfit?.amount == -4 && report.highestProfitPeriod?.amount == -4)
    #expect(report.highestProfitPeriod?.description == "2024-01-03")
    #expect(report.highestExpensePeriod?.amount == 0 && report.largestExpense == nil)
    let text = StatsRowText(row: sale, book: book, zone: .gmt)
    #expect(text.title == "订单" && text.images.count == 2)
    #expect(text.meta == "咖啡 · 卖出 1 个 · 手续费 " + book.money(3) + " · 01:01")
}

@Test @MainActor func statsRingSectorsAndHitAreas() throws {
    let items = [
        StatsSlice(id: "a", name: "甲", amount: 75), StatsSlice(id: "b", name: "乙", amount: 25),
        StatsSlice(id: "c", name: "丙", amount: 0),
    ]
    let arcs = StatsSector.sectors(items, total: 100)
    #expect(arcs.count == 2 && arcs[0].end == 262.5)
    #expect(arcs[1].start == 267.5 && arcs[1].end == 355)
    let bounds = CGRect(x: 0, y: 0, width: 300, height: 288)
    for arc in arcs {
        let path = arc.path(in: bounds)
        #expect(path.contains(arc.midpoint(in: bounds.size)))
        #expect(!path.contains(CGPoint(x: 150, y: 144)))
    }
    #expect(StatsSector.sectors([], total: 0).isEmpty)
    let single = StatsSector.sectors([items[0]], total: 75)
    #expect(single.first?.end == 355)
}

@Test func statsBarAndLineCoordinates() {
    let size = CGSize(width: 320, height: 256)
    let bars = StatsPlot(values: [0, 10, 20], chart: .bar, size: size)
    #expect(bars.step == 5 && bars.barWidth == 40)
    #expect(bars.nearest(to: CGPoint(x: 100, y: 100)) == 0)
    #expect(bars.nearest(to: CGPoint(x: 321, y: 100)) == nil)
    let lines = StatsPlot(values: [20, 0, 20], chart: .line, size: size)
    #expect(lines.points.first?.x == 40 && lines.points.last?.x == 320)
    #expect(lines.nearest(to: CGPoint(x: 180, y: 100)) == 1)
    #expect(lines.curve().boundingRect == lines.bounds)
    #expect(StatsPlot.tickStep(maximum: 0) == 1)
}

@Test @MainActor func statsModelDetailOverlayAndJump() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = try HomeReviewSource()
    let model = try await source.makeModel(directory: directory)
    model.select(.stats)
    model.setPeriod(.year, date: model.date)
    #expect(model.switchBook("trade"))
    let book = try #require(model.book)
    let timeline = try #require(model.timeline)
    let report = StatsProjection(book: book, timeline: timeline, period: model.period)
    #expect(report.balance == -Decimal(746) / 10 && timeline.third == Decimal(264) / 10)
    #expect(report.cost == 101 && report.profit == Decimal(264) / 10)
    #expect(LedgerMoney.format(report.yieldPercent, code: nil) == "26.14")
    #expect(model.switchBook("life"))
    #expect(model.period == .year)
    let coffee = try #require(model.input?.rows.first { $0.recordID == "coffee" })
    model.stats.open(StatsSlice(id: "food", name: "餐饮"), at: 1)
    let target = model.stats.detail
    model.overlay = .images(["review-icon"])
    model.overlay = nil
    model.overlay = .edit(coffee)
    model.overlay = nil
    #expect(model.stats.detail == target && model.tab == .stats)
    model.changeQuery {
        $0.type = .income
        $0.amount = .largest
    }
    model.openTransactionOnHome(coffee)
    #expect(model.currentLedgerID == "life" && model.tab == .home && model.stats.detail == nil)
    #expect(model.query.type == nil && model.query.amount == .off && model.date.ms == coffee["date"]?.millis)
    #expect(model.consumeJump() == "coffee")
    #expect(model.consumeJump() == nil)
}

@Test @MainActor func tabReturnReusesUnfilteredPageAndHonorsBudget() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = try await HomeReviewSource().makeModel(directory: directory)
    let initial = try #require(model.pages?.current)
    model.changeQuery {
        $0.type = .income
        $0.amount = .largest
        $0.newest = false
    }
    #expect(model.pages?.home === initial)
    #expect(model.pages?.current !== initial)
    model.select(.stats)
    #expect(model.pages?.current.report.expense == 30)
    model.select(.home)
    #expect(model.query == initial.query)
    #expect(model.pages?.current === initial)
    model.select(.stats)
    model.setPeriod(.year, date: model.date)
    let annual = try #require(model.pages?.current)
    let preferred = try #require(model.pages?.home)
    #expect(annual.report.period == .year)
    #expect(preferred.report.period == .month)
    model.select(.settings)
    model.select(.home)
    #expect(model.pages?.current === preferred)
    model.changeBudget(.amount(.month, .expense, 99))
    model.select(.ledgers)
    model.select(.home)
    #expect(model.timeline?.budget?.limit == 99)
    await model.refresh()
    #expect(model.timeline?.budget?.limit == 99)
}

@Test @MainActor func tabReportsRefreshAfterEditAndBookSwitch() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = try await HomeReviewSource().makeModel(directory: directory)
    let initial = try #require(model.pages?.current)
    let coffee = try #require(model.input?.rows.first { $0.recordID == "coffee" })
    let totals = try #require(model.ledgerCards.first { $0.id == "life" }?.totals)
    let updated = await model.update([coffee], changes: ["isDeleted": .bool(true)])
    #expect(updated)
    model.select(.stats)
    #expect(model.pages?.current !== initial)
    #expect(model.pages?.current.report.expense == Decimal(175) / 10)
    model.select(.ledgers)
    #expect(model.ledgerCards.first { $0.id == "life" }?.totals.expense == totals.expense - Decimal(125) / 10)
    #expect(model.switchBook("trade"))
    model.select(.stats)
    let book = try #require(model.book)
    let timeline = try #require(model.timeline)
    let report = StatsProjection(book: book, timeline: timeline, period: model.period)
    #expect(book.id == "trade" && model.pages?.current.report.expense == report.expense)
    model.clearSession()
    #expect(model.pages == nil && model.ledgerCards.isEmpty)
}
