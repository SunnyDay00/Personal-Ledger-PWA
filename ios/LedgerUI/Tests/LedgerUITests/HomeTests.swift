import Foundation
import LedgerCore
import Testing

@testable import LedgerUI

private let utc = TimeZone(secondsFromGMT: 0)!
private let january: Int64 = 1_704_067_200_000  // 2024-01-01, Monday
private let day: Int64 = 86_400_000

private func entry(_ id: String, _ kind: String, _ amount: Decimal, _ offset: Int64) -> Fields {
    [
        "id": .string(id), "ledgerId": .string("l"), "categoryId": .string("c"), "type": .string(kind),
        "amount": .number(amount), "date": .number(Decimal(january + offset * day)),
    ]
}

private func makeBook(_ rows: [Fields], trading: Bool = false, budget: Bool = true) throws -> HomeBook {
    let record: Fields = ["id": .string("l"), "ledgerType": .string(trading ? "trading" : "accounting")]
    let config: Fields = [
        "enabled": .bool(budget), "displayType": .string("week"),
        "notifyThreshold": .number(80), "targets": .object(["week": .object(["expense": .number(100)])]),
    ]
    let data = HomeInput(books: [record], categories: [], rows: rows, settings: ["budget": .object(config)])
    return try HomeBook(record, in: data)
}

@Test func filteredRowsDoNotChangeSummaryOrBudget() throws {
    var deleted = entry("gone", "expense", 500, 0)
    deleted["isDeleted"] = .bool(true)
    var other = entry("elsewhere", "income", 500, 0)
    other["ledgerId"] = .string("other")
    let book = try makeBook([
        entry("i", "income", 100, 0), entry("e", "expense", 30, 0),
        entry("next", "income", 500, 7), deleted, other,
    ])
    #expect(book.preferredPeriod == .week)
    let query = HomeQuery(date: Date(ms: january), period: .week, type: .expense)
    let result = try HomeProjection(book: book, query: query, zone: utc)
    #expect(result.title == "01.01 - 01.07")
    #expect(result.income == 100 && result.expense == 30 && result.third == 70)
    #expect(result.budget?.left == 70)
    #expect(result.sections.count == 1 && result.sections.first?.income == 0)
    #expect(result.sections.first?.rows.map(\.recordID) == ["e"])
}

@Test func amountSortSpansDaysAndUsesDateForTies() throws {
    let book = try makeBook(
        [
            entry("a", "income", 90, 0), entry("b", "expense", 90, 1),
            entry("c", "expense", 100, 0),
        ], budget: false)
    var query = HomeQuery(date: Date(ms: january))
    func view() throws -> HomeProjection { try HomeProjection(book: book, query: query, zone: utc) }
    let initial = try view()
    #expect(initial.title == "2024年 01月")
    #expect(initial.budget == nil)
    #expect(initial.sections.map(\.day) == [Date(ms: january + day), Date(ms: january)])
    query.amount = query.amount.next
    let descending = try view()
    #expect(descending.sections.count == 1 && descending.sections[0].day == nil)
    #expect(descending.sections[0].rows.map(\.recordID) == ["c", "b", "a"])
    query.newest = false
    query.amount = query.amount.next
    let ascending = try view()
    #expect(ascending.sections[0].rows.map(\.recordID) == ["a", "b", "c"])
    query.amount = query.amount.next
    let restored = try view()
    #expect(restored.sections.first?.day == Date(ms: january))
}

@Test func budgetUsesStrictLimits() throws {
    let query = HomeQuery(date: Date(ms: january), period: .week)
    func budget(_ expense: Decimal) throws -> HomeBudget? {
        let book = try makeBook([entry("one", "expense", expense, 0)])
        return try HomeProjection(book: book, query: query, zone: utc).budget
    }
    let threshold = try budget(80)
    let near = try budget(81)
    let full = try budget(100)
    let exceeded = try budget(110)
    #expect(threshold?.status == .normal)
    #expect(near?.status == .warning && full?.status == .warning)
    #expect(exceeded?.status == .over && exceeded?.left == -10 && exceeded?.progress == 1)
}

@Test func tradingSeparatesLifetimeAllocationsAndPeriodProfit() throws {
    var buy = entry("b", "expense", 202, -1)
    buy["tradeQuantity"] = .number(2)
    buy["tradeGrossAmount"] = .number(200)
    buy["tradeFeeRate"] = .number(1)
    var sale = entry("s", "income", 130, 0)
    sale["tradeQuantity"] = .number(1)
    sale["tradeAllocations"] = .array([.object(["buyTransactionId": .string("b"), "quantity": .number(1)])])
    var later = sale
    later["id"] = .string("later")
    later["date"] = .number(Decimal(january + 32 * day))
    let book = try makeBook([later, sale, buy], trading: true)
    let view = try HomeProjection(book: book, query: HomeQuery(date: Date(ms: january)), zone: utc)
    #expect(view.budget == nil && book.preferredPeriod == nil)
    #expect(view.income == 130 && view.expense == 0 && view.third == 29)
    #expect(book.details["b"]?.sold == 2 && book.details["b"]?.profit == 58)
    #expect(book.details["s"]?.profit == 29)
    sale["tradeAllocations"] = nil
    let fifo = try makeBook([sale, buy], trading: true)
    #expect(fifo.details["b"]?.sold == 0 && fifo.details["s"]?.profit == 29)
}

@Test func lastBookAndExchangeFallback() {
    let a: Fields = ["id": .string("first")]
    let b: Fields = ["id": .string("last"), "displayCurrency": .string("USD")]
    var input = HomeInput(books: [a, b], categories: [], rows: [], preferences: ["lastLedgerId": "last"])
    #expect(input.selectedBook == b)
    input.preferences["lastLedgerId"] = "deleted"
    #expect(input.selectedBook == a)
    let missing = LedgerMoney(book: b, rates: [:])
    #expect(missing.code == "CNY" && missing(100, symbol: false) == "100")
    let cached = LedgerMoney(book: b, rates: ["USD": .number(Decimal(15) / 100)])
    #expect(cached(10, symbol: false) == "1.50")
}

@Test func syncIndicatorPriority() {
    var input = HomeInput(books: [], categories: [], rows: [], queued: 12, lastFailure: "失败")
    var status = LedgerSyncStatus()
    status.online = false
    status.syncing = true
    status.error = "错误"
    #expect(SyncIndicator(input: input, status: status).icon == "Cloud")
    input.loggedIn = true
    #expect(SyncIndicator(input: input, status: status).icon == "WifiOff")
    status.online = true
    #expect(SyncIndicator(input: input, status: status).icon == "RefreshCw")
    status.syncing = false
    #expect(SyncIndicator(input: input, status: status).icon == "CloudOff")
    status.error = nil
    #expect(SyncIndicator(input: input, status: status).icon == "CloudUpload")
    input.queued = 0
    #expect(SyncIndicator(input: input, status: status).icon == "CloudOff")
    input.lastFailure = nil
    #expect(SyncIndicator(input: input, status: status).label == "已同步")
}
