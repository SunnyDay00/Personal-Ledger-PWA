import Foundation
import LedgerCore

enum StatsChart: String, CaseIterable {
    case pie = "PieChart"
    case bar = "BarChart2"
    case line = "LineChart"

    var label: String {
        switch self {
        case .pie: "占比"
        case .bar: "对比"
        case .line: "走势"
        }
    }
}

enum StatsGrouping: String {
    case category = "分类"
    case group = "分组"
}

/// Preserve the original heading and palette index while an edit can move the last row out of a detail.
struct StatsTarget: Equatable {
    let id: String
    let name: String
    let colorIndex: Int
    let grouping: StatsGrouping
    let type: LedgerEntryType
}

struct StatsSelection: Equatable {
    var chart: StatsChart = .pie
    var type: LedgerEntryType = .expense
    var grouping: StatsGrouping = .category
    var detail: StatsTarget?

    mutating func open(_ item: StatsSlice, at index: Int) {
        detail = StatsTarget(id: item.id, name: item.name, colorIndex: index, grouping: grouping, type: type)
    }
}

struct StatsSlice: Identifiable {
    let id: String
    let name: String
    var amount: Decimal = 0
    var rows: [Fields] = []

    func percent(of total: Decimal) -> Int {
        guard total > 0 else { return 0 }
        var value = amount * 100 / total
        var result = Decimal.zero
        NSDecimalRound(&result, &value, 0, .plain)
        return NSDecimalNumber(decimal: result).intValue
    }
}

struct StatsBucket: Identifiable {
    let id: String
    let label: String
    var income: Decimal = 0
    var expense: Decimal = 0
    var profit: Decimal?
    func amount(_ type: LedgerEntryType) -> Decimal { type == .income ? income : expense }
}

struct StatsPeak {
    let amount: Decimal
    let description: String
}

/// One snapshot for the full reporting period. List sorting, filters and the home
/// budget do not affect any of these calculations. All calculations use CNY.
struct StatsProjection: Sendable {
    static let ungroupedID = "__ungrouped__"
    let title: String
    let period: Period
    let income: Decimal
    let expense: Decimal
    let count: Int
    let days: Decimal
    let cost: Decimal
    let profit: Decimal
    let mostFrequent: String
    let series: [StatsBucket]
    let largestExpense: StatsPeak?
    let largestIncome: StatsPeak?
    let largestProfit: StatsPeak?
    let highestExpensePeriod: StatsPeak?
    let highestIncomePeriod: StatsPeak?
    let highestProfitPeriod: StatsPeak?
    private let categories: [LedgerEntryType: [StatsSlice]]
    private let groups: [LedgerEntryType: [StatsSlice]]

    var balance: Decimal { income - expense }
    var average: Decimal { count > 0 ? (income + expense) / Decimal(count) : 0 }
    var yieldPercent: Decimal { cost > 0 ? profit / cost * 100 : 0 }
    var periodUnit: String { period == .year ? "月" : "天" }

    func slices(_ type: LedgerEntryType, _ grouping: StatsGrouping) -> [StatsSlice] {
        (grouping == .group ? groups : categories)[type] ?? []
    }

    func detail(_ target: StatsTarget, zone: TimeZone = .current) -> StatsDetail {
        let slice = slices(target.type, target.grouping).first { $0.id == target.id }
        return StatsDetail(rows: slice?.rows ?? [], zone: zone)
    }

    init(book: HomeBook, timeline: HomeProjection, period: Period, zone: TimeZone = .current) {
        title = timeline.title
        self.period = period
        income = timeline.income
        expense = timeline.expense
        let range = timeline.interval
        let rows = timeline.periodRows
        count = rows.count
        // StatsView calculates ceil((inclusiveEnd - start) / 86400000), even across DST.
        days = Decimal(max(1, (range.upperBound - 1 - range.lowerBound + 86_399_999) / 86_400_000))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let yearly = period == .year

        func bucketKey(_ day: SearchDay) -> String {
            yearly ? String(format: "%04d-%02d", day.year, day.month) : day.text
        }
        var buckets: [StatsBucket] = []
        var indexByKey: [String: Int] = [:]
        var date = Date(ms: range.lowerBound)
        while date.ms < range.upperBound {
            let day = SearchDay(date, zone: zone)
            let key = bucketKey(day)
            let label = yearly ? "\(day.month)月" : String(format: "%02d", day.day)
            indexByKey[key] = buckets.count
            buckets.append(StatsBucket(id: key, label: label))
            guard let next = calendar.date(byAdding: yearly ? .month : .day, value: 1, to: date), next > date
            else { break }
            date = calendar.startOfDay(for: next)
        }

        // Statistics includes hidden entry groups. The first live group owns each ID.
        var owners: [String: Fields] = [:]
        for group in book.groups {
            for id in group["categoryIds"]?.array?.compactMap(\.string) ?? [] where owners[id] == nil {
                owners[id] = group
            }
        }
        var byCategory = SliceBuilder()
        var byGroup = SliceBuilder()
        var nameOrder: [String] = []
        var frequency: [String: Int] = [:]
        var usedBuckets: [Int] = []
        var seen = Set<Int>()
        var expensePeak: StatsPeak?
        var incomePeak: StatsPeak?
        var profitPeak: StatsPeak?
        var realized = Decimal.zero
        var realizedCost = Decimal.zero
        for row in rows {
            guard let ms = row["date"]?.millis, let amount = row["amount"]?.number,
                let kind = row["type"]?.string.flatMap(LedgerEntryType.init(rawValue:))
            else { continue }
            let day = SearchDay(Date(ms: ms), zone: zone)
            guard let slot = indexByKey[bucketKey(day)] else { continue }
            if seen.insert(slot).inserted { usedBuckets.append(slot) }
            let id = row["categoryId"]?.string ?? ""
            let category = book.byID[id]
            let name = category?["name"]?.string ?? "未知"
            let group = owners[id]
            byCategory.add(row, kind, amount, id: category?.recordID ?? "unknown:" + id, name: name)
            byGroup.add(
                row, kind, amount, id: group?.recordID ?? Self.ungroupedID, name: group?["name"]?.string ?? "未分组")
            if frequency[name] == nil { nameOrder.append(name) }
            frequency[name, default: 0] += 1
            let desc = name + " · " + String(format: "%02d-%02d", day.month, day.day)
            if kind == .expense {
                buckets[slot].expense += amount
                if expensePeak == nil || amount > (expensePeak?.amount ?? 0) {
                    expensePeak = StatsPeak(amount: amount, description: desc)
                }
            } else {
                buckets[slot].income += amount
                if incomePeak == nil || amount > (incomePeak?.amount ?? 0) {
                    incomePeak = StatsPeak(amount: amount, description: desc)
                }
                guard book.trading else { continue }
                // Inventory was replayed from the first buy, not just the visible dates.
                // The period summary includes partial matches. Peaks require a fully costed sale.
                if let result = book.realized[row.recordID] {
                    realized += result
                    realizedCost += amount - result
                }
                if let value = book.details[row.recordID]?.profit, book.realized[row.recordID] != nil {
                    buckets[slot].profit = (buckets[slot].profit ?? 0) + value
                    if profitPeak == nil || value > (profitPeak?.amount ?? 0) {
                        profitPeak = StatsPeak(amount: value, description: desc)
                    }
                }
            }
        }

        func peak(_ key: (StatsBucket) -> Decimal?) -> StatsPeak? {
            var best: StatsPeak?
            for slot in usedBuckets {
                let item = buckets[slot]
                if let value = key(item), best == nil || value > (best?.amount ?? 0) {
                    best = StatsPeak(amount: value, description: item.id)
                }
            }
            return best
        }
        categories = byCategory.sorted()
        groups = byGroup.sorted()
        series = buckets
        cost = LedgerMath.rounded(realizedCost)
        profit = LedgerMath.rounded(realized)
        largestExpense = expensePeak
        largestIncome = incomePeak
        largestProfit = profitPeak
        highestExpensePeriod = peak { $0.expense }
        highestIncomePeriod = peak { $0.income }
        highestProfitPeriod = peak { $0.profit }
        if let winner = nameOrder.max(by: { (frequency[$0] ?? 0) < (frequency[$1] ?? 0) }) {
            mostFrequent = "\(winner) (\(frequency[winner] ?? 0)次)"
        } else {
            mostFrequent = "-"
        }
    }
}

private struct SliceBuilder {
    private var positions: [LedgerEntryType: [String: Int]] = [:]
    private var items: [LedgerEntryType: [StatsSlice]] = [:]

    mutating func add(_ row: Fields, _ type: LedgerEntryType, _ amount: Decimal, id: String, name: String) {
        let index: Int
        if let position = positions[type]?[id] {
            index = position
        } else {
            index = items[type]?.count ?? 0
            positions[type, default: [:]][id] = index
            items[type, default: []].append(StatsSlice(id: id, name: name))
        }
        items[type]?[index].amount += amount
        items[type]?[index].rows.append(row)
    }

    func sorted() -> [LedgerEntryType: [StatsSlice]] {
        items.mapValues { $0.sorted { $0.amount > $1.amount } }
    }
}

struct StatsDetail {
    let sections: [HomeSection]
    let total: Decimal
    let count: Int

    init(rows: [Fields], zone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let sorted = rows.sorted { a, b in
            let first = a["date"]?.millis ?? 0
            let second = b["date"]?.millis ?? 0
            if first != second { return first > second }
            return (a["createdAt"]?.millis ?? 0) > (b["createdAt"]?.millis ?? 0)
        }
        var days: [HomeSection] = []
        var sum = Decimal.zero
        for row in sorted {
            let day = calendar.startOfDay(for: Date(ms: row["date"]?.millis ?? 0))
            if days.last?.day != day { days.append(HomeSection(day: day)) }
            days[days.count - 1].append(row)
            sum += row["amount"]?.number ?? 0
        }
        sections = days
        total = sum
        count = rows.count
    }
}
