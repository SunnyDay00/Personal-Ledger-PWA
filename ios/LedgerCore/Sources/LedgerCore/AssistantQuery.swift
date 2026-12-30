import Foundation

public struct AssistantFailure: Error, Sendable {
    public let message: String
    init(_ message: String) { self.message = message }
}

extension Dictionary where Key == String, Value == LedgerValue {
    func text(_ key: String, _ fallback: String = "") -> String { self[key]?.string ?? fallback }
    func list(_ key: String) -> [Fields] { self[key]?.array?.compactMap(\.object) ?? [] }
    var tradeBook: Bool { text("ledgerType") == "trading" }
    var amountCNY: Decimal { self["amount"]?.number ?? 0 }
    var queryDate: Int64 { self["date"]?.millis ?? 0 }
    func kind(in book: Fields) -> String {
        guard book.tradeBook else { return text("type") }
        return text("tradeAction", text("type") == "income" ? "sell" : "buy")
    }
}

extension LedgerValue {
    static func count(_ n: Int) -> Self { .number(Decimal(n)) }
    static func strings(_ values: [String]) -> Self { .array(values.map(Self.string)) }
    static func records(_ rows: [Fields]) -> Self { .array(rows.map(Self.object)) }
    static func yuan(_ value: Decimal) -> Self { .number(LedgerMath.rounded(value)) }
}

struct AssistantCalendar: Sendable {
    let now: Date
    let calendar: Calendar

    init(now: Date = .now, zone: TimeZone = .current) {
        self.now = now
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        cal.firstWeekday = 2
        calendar = cal
    }

    func label(_ date: Date, unit: String = "day") -> String {
        let day = unit == "week" ? calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date : date
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: day)
        var value = String(format: "%04d", c.year ?? 0)
        if unit != "year" { value += String(format: "-%02d", c.month ?? 0) }
        if unit != "year" && unit != "month" { value += String(format: "-%02d", c.day ?? 0) }
        if unit == "time" || unit == "seconds" {
            value += String(format: " %02d:%02d", c.hour ?? 0, c.minute ?? 0)
        }
        if unit == "seconds" { value += String(format: ":%02d", c.second ?? 0) }
        return value
    }

    func range(_ args: Fields) throws -> (ClosedRange<Int64>, String) {
        func parse(_ value: String) -> Date? {
            guard value.utf8.count == 10 else { return nil }
            let parts = value.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                label(day) == value
            else { return nil }
            return day
        }
        var start = parse(args.text("start_date"))
        let end = parse(args.text("end_date"))
        let explicit = start != nil || end != nil
        var period = "全部时间"
        if !explicit {
            switch args.text("date_preset") {
            case "last_15_days":
                period = "最近15个自然日"
                start = calendar.date(byAdding: .day, value: -14, to: now)
            case "last_6_months":
                period = "最近6个自然月"
                start = calendar.date(byAdding: .month, value: -6, to: now)
            case "last_12_months":
                period = "最近12个自然月"
                start = calendar.date(byAdding: .year, value: -1, to: now)
            case "this_week":
                period = "本周"
                start = calendar.dateInterval(of: .weekOfYear, for: now)?.start
            case "this_month":
                period = "本月"
                start = calendar.dateInterval(of: .month, for: now)?.start
            case "this_year":
                period = "今年"
                start = calendar.dateInterval(of: .year, for: now)?.start
            default: break
            }
        }
        guard let tomorrow = calendar.dateInterval(of: .day, for: end ?? now)?.end else {
            throw LedgerFailure.invalidRecord
        }
        let lower =
            start.map { Int64((calendar.startOfDay(for: $0).timeIntervalSince1970 * 1000).rounded()) } ?? Int64.min
        let upper = Int64((tomorrow.timeIntervalSince1970 * 1000).rounded()) - 1
        guard lower <= upper else { throw AssistantFailure("开始日期不能晚于结束日期") }
        let dates = (start.map { label($0) } ?? "最早记录") + " 至 " + label(end ?? now)
        return (lower...upper, (explicit ? dates : period) + "（" + dates + "）")
    }
}

/// Single read-only snapshot for the entire question. Never encode this snapshot as a tool result.
struct AssistantCatalog: Sendable {
    let books, categories, groups, rows: [Fields]
    let rates: Fields
    let clock: AssistantCalendar
    let defaultID: String

    func execute(_ name: String, _ args: Fields) throws -> Fields {
        let resolved = try AssistantQuery(self, args)
        switch name {
        case "get_ledger_catalog": return resolved.directory()
        case "find_transactions": return resolved.details(args)
        case "aggregate_transactions": return resolved.aggregate(args)
        case "get_trading_summary": return try resolved.trading()
        default: throw AssistantFailure("不支持的只读工具：\(name)")
        }
    }
}

extension LedgerDatabase {
    func assistantCatalog(defaultID: String, clock: AssistantCalendar) throws -> AssistantCatalog {
        let dataset = try activeID()
        let raw =
            try storage.records(dataset, .preferences, id: "personal-ledger-exchange-rates:CNY").first?.value.text(
                "raw") ?? ""
        let snapshot = try? JSONDecoder().decode(Fields.self, from: Data(raw.utf8))
        return try AssistantCatalog(
            books: rows(.ledgers).filter { !$0.deleted },
            categories: rows(.categories), groups: rows(.categoryGroups),
            rows: rows(.transactions).filter { !$0.deleted }.sorted {
                $0.queryDate == $1.queryDate ? $0.text("id") > $1.text("id") : $0.queryDate > $1.queryDate
            }, rates: snapshot?["rates"]?.object ?? [:], clock: clock, defaultID: defaultID)
    }
}

struct AssistantQuery {
    let data: AssistantCatalog
    let books, categories, groups, rows: [Fields]
    let byBook, byCategory, firstGroup: [String: Fields]
    let dates: ClosedRange<Int64>
    let period: String
    let labels: [String]

    init(_ data: AssistantCatalog, _ args: Fields) throws {
        func names(_ key: String) -> [String] {
            let all =
                args[key]?.array?.compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
            return Array(all.filter { !$0.isEmpty }.prefix(20))
        }
        func resolve(_ names: [String], from list: [Fields], type: String) throws -> [Fields] {
            var result: [Fields] = []
            for raw in names {
                let name = raw.lowercased()
                let exact = list.filter { $0.text("name").lowercased() == name }
                let found = exact.isEmpty ? list.filter { $0.text("name").lowercased().contains(name) } : exact
                guard let first = found.first else { throw AssistantFailure("没有找到\(type)“\(raw)”") }
                if found.count > 1 {
                    let options = found.map { $0.text("name") }.joined(separator: "、")
                    throw AssistantFailure("\(type)“\(raw)”有多个匹配项：\(options)")
                }
                if !result.contains(first) { result.append(first) }
            }
            return result
        }
        let requested = names("ledger_names")
        let live = data.books.filter { !$0.deleted }
        let selected: [Fields]
        if !requested.isEmpty {
            selected = try resolve(requested, from: live, type: "账本")
        } else if args.text("ledger_scope") == "all" {
            selected = live
        } else if let bound = live.first(where: { $0.text("id") == data.defaultID }) {
            selected = [bound]
        } else {
            throw AssistantFailure("该对话绑定的账本已不存在，请新建对话后重试")
        }
        let lookup = Dictionary(uniqueKeysWithValues: selected.map { ($0.text("id"), $0) })
        let cats = data.categories.filter { lookup[$0.text("ledgerId")] != nil }
        let sets = data.groups.filter { lookup[$0.text("ledgerId")] != nil && !$0.deleted }
        let picked = try resolve(names("category_names"), from: cats.filter { !$0.deleted }, type: "分类")
        let grouped = try resolve(names("category_group_names"), from: sets, type: "分类组")
        let ids = Set(picked.map { $0.text("id") })
        let members = Set(grouped.flatMap { $0["categoryIds"]?.array?.compactMap(\.string) ?? [] })
        let (bounds, label) = try data.clock.range(args)
        let kind = args.text("transaction_kind")
        let typed = ["expense", "income", "buy", "sell"].contains(kind)
        let note = args.text("note_keyword").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let minimum = args["min_amount_cny"]?.number
        let maximum = args["max_amount_cny"]?.number
        var filters: [String] = []
        if typed { filters.append("类型：" + kind) }
        if !picked.isEmpty { filters.append("分类：" + picked.map { $0.text("name") }.joined(separator: "、")) }
        if !grouped.isEmpty { filters.append("分类组：" + grouped.map { $0.text("name") }.joined(separator: "、")) }
        if !note.isEmpty { filters.append("备注包含：" + args.text("note_keyword")) }
        if let minimum { filters.append("最低金额：¥\(minimum)") }
        if let maximum { filters.append("最高金额：¥\(maximum)") }
        self.data = data
        books = selected
        byBook = lookup
        categories = cats
        byCategory = Dictionary(uniqueKeysWithValues: cats.map { ($0.text("id"), $0) })
        groups = sets
        var membership: [String: Fields] = [:]
        for group in sets {
            for id in group["categoryIds"]?.array?.compactMap(\.string) ?? [] where membership[id] == nil {
                membership[id] = group
            }
        }
        firstGroup = membership
        dates = bounds
        period = label
        labels = filters
        rows = data.rows.filter { row in
            guard !row.deleted, let book = lookup[row.text("ledgerId")], bounds.contains(row.queryDate) else {
                return false
            }
            if typed && row.kind(in: book) != kind { return false }
            if !picked.isEmpty && !ids.contains(row.text("categoryId")) { return false }
            if !grouped.isEmpty && !members.contains(row.text("categoryId")) { return false }
            if !note.isEmpty && !row.text("note").lowercased().contains(note) { return false }
            if let minimum, row.amountCNY < minimum { return false }
            if let maximum, row.amountCNY > maximum { return false }
            return true
        }
    }
}
