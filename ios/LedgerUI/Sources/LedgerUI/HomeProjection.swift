import Foundation
import LedgerCore

enum AmountOrder: CaseIterable {
    case off, largest, smallest

    var next: Self { self == .off ? .largest : (self == .largest ? .smallest : .off) }
    var label: String { self == .off ? "金额" : (self == .largest ? "金额↓" : "金额↑") }
    var icon: String { self == .off ? "Coins" : (self == .largest ? "ArrowDownCircle" : "ArrowUpCircle") }
}

struct HomeQuery {
    var date: Date = .now
    var period: Period = .month
    var type: LedgerEntryType?
    var newest = true
    var amount: AmountOrder = .off

    mutating func move(_ steps: Int, zone: TimeZone = .current) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let unit: Calendar.Component = period == .week ? .weekOfYear : (period == .month ? .month : .year)
        date = cal.date(byAdding: unit, value: steps, to: date) ?? date
    }
}

struct HomeSection: Identifiable {
    let day: Date?
    enum ID: Hashable {
        case day(Date)
        case byAmount
    }
    var id: ID { day.map(ID.day) ?? .byAmount }
    var rows: [Fields] = []
    var income: Decimal = 0
    var expense: Decimal = 0

    mutating func append(_ item: Fields) {
        rows.append(item)
        let amount = item["amount"]?.number ?? 0
        if item["type"] == .string("income") { income += amount } else { expense += amount }
    }
}

struct HomeBudget {
    let limit: Decimal
    let left: Decimal
    let progress: Double
    let status: LedgerMath.Summary.BudgetState

    init(settings: Fields, period: Period, summary: LedgerMath.Summary) {
        let target = settings["targets"]?.object?[period.rawValue]?.object
        let fallback: Decimal = period == .week ? 1000 : (period == .month ? 5000 : 60000)
        limit = target?["expense"]?.number ?? fallback
        left = limit - summary.expense
        let ratio = limit > 0 ? summary.expense / limit : 0
        progress = min(1, max(0, NSDecimalNumber(decimal: ratio).doubleValue))
        status = summary.budget(limit: limit, threshold: settings["notifyThreshold"]?.number ?? 80)
    }
}

struct HomeProjection {
    let title: String
    let income: Decimal
    let expense: Decimal
    let third: Decimal
    let budget: HomeBudget?
    let sections: [HomeSection]

    init(book: HomeBook, query: HomeQuery, zone: TimeZone = .current) throws {
        let range = try LedgerMath.bounds(query.period, date: query.date, zone: zone)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        func monthDay(_ ms: Int64) -> String {
            let date = Date(ms: ms)
            return String(format: "%02d.%02d", cal.component(.month, from: date), cal.component(.day, from: date))
        }
        let year = cal.component(.year, from: query.date)
        switch query.period {
        case .week: title = monthDay(range.lowerBound) + " - " + monthDay(range.upperBound - 1)
        case .month: title = String(format: "%04d年 %02d月", year, cal.component(.month, from: query.date))
        case .year: title = "\(year)年"
        }

        let rows = book.rows.filter { row in
            guard let date = row["date"]?.millis else { return false }
            return range.contains(date)
        }
        let totals = try LedgerMath.summary(rows, ledgerID: book.id, period: range)
        income = totals.income
        expense = totals.expense
        third =
            book.trading
            ? LedgerMath.rounded(rows.reduce(Decimal.zero) { $0 + (book.realized[$1.recordID] ?? 0) })
            : totals.balance
        budget = book.budget.map { HomeBudget(settings: $0, period: query.period, summary: totals) }

        // Filtering and either sort affect the list and its daily subtotals only.
        let filtered = rows.filter { query.type == nil || $0["type"]?.string == query.type?.rawValue }
        let sorted = filtered.sorted { a, b in
            if query.amount != .off {
                let x = abs(a["amount"]?.number ?? 0)
                let y = abs(b["amount"]?.number ?? 0)
                if x != y { return query.amount == .largest ? x > y : x < y }
            }
            let x = a["date"]?.millis ?? 0
            let y = b["date"]?.millis ?? 0
            return query.newest ? x > y : x < y
        }
        var groups: [HomeSection] = []
        for row in sorted {
            let date = Date(ms: row["date"]?.millis ?? 0)
            let day = query.amount == .off ? cal.startOfDay(for: date) : nil
            if groups.isEmpty || groups.last?.day != day { groups.append(HomeSection(day: day)) }
            groups[groups.count - 1].append(row)
        }
        sections = groups
    }
}
