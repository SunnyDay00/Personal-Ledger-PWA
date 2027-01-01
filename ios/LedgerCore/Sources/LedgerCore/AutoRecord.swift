import Foundation

public enum AutoRecordIssue: Error, Equatable, LocalizedError, Sendable {
    case name, book, category, amount, time, weekdays, changed
    public var errorDescription: String? {
        switch self {
        case .name: "请输入记录名称"
        case .book: "请选择普通记账本"
        case .category: "请选择分类"
        case .amount: "请输入大于 0 的金额"
        case .time: "请选择有效时间"
        case .weekdays: "每周自动记录至少选择一天"
        case .changed: "自动记录已变化，请重新打开后再操作。"
        }
    }
}

public struct AutoRecordSchedule: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case daily, weekly, monthly }
    public static let days = ["日", "一", "二", "三", "四", "五", "六"]
    public var kind: Kind = .daily
    public var time = "08:00"
    public var weekdays: Set<Int> = [1]
    public var dayOfMonth = 1

    static func validTime(_ value: String) -> Bool {
        value.utf8.count == 5
            && value.range(of: #"^([01][0-9]|2[0-3]):[0-5][0-9]$"#, options: .regularExpression) != nil
    }
    init(_ fields: Fields = [:]) {
        kind = Kind(rawValue: fields.text("kind")) ?? .daily
        let input = fields.text("time").trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.validTime(input) { time = input }
        if kind == .weekly {
            let valid = (fields["weekdays"]?.array ?? []).compactMap { value -> Int? in
                guard let day = value.millis.map({ Int($0) }) ?? value.string.flatMap({ Int($0) }),
                    (0...6).contains(day)
                else { return nil }
                return day
            }
            weekdays = valid.isEmpty ? [1] : Set(valid)
        }
        if kind == .monthly {
            let value = fields["dayOfMonth"]
            let day = value?.millis ?? value?.string.flatMap({ Int64($0) }) ?? 1
            dayOfMonth = Int(min(31, max(1, day)))
        }
    }
    public var label: String {
        switch kind {
        case .daily: return "每天 \(time)"
        case .weekly:
            let names = weekdays.sorted().filter { Self.days.indices.contains($0) }.map { "周" + Self.days[$0] }
            return "每周" + names.joined(separator: "、") + " " + time
        case .monthly: return "每月\(dayOfMonth)日 \(time)"
        }
    }

    func fields(over original: Fields = [:]) throws -> Fields {
        guard Self.validTime(time) else { throw AutoRecordIssue.time }
        var fields = original
        fields["kind"] = .string(kind.rawValue)
        fields["time"] = .string(time)
        fields["weekdays"] = nil
        fields["dayOfMonth"] = nil
        switch kind {
        case .daily: break
        case .weekly:
            guard !weekdays.isEmpty, weekdays.isSubset(of: Set(0...6)) else { throw AutoRecordIssue.weekdays }
            fields["weekdays"] = .array(weekdays.sorted().map { .count($0) })
        case .monthly: fields["dayOfMonth"] = .count(min(31, max(1, dayOfMonth)))
        }
        return fields
    }
}

/// Only known scheduling fields reach the screen. The stored object is patched in place.
public struct AutoRecordRule: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let icon: String
    public let enabled: Bool
    public let ledgerID: String
    public let type: String
    public let categoryID: String
    public let amount: Decimal
    public let schedule: AutoRecordSchedule
    public let createdAt: Int64
    public let lastRunAt: Int64

    init?(_ fields: Fields) {
        let name = fields.text("name").trimmingCharacters(in: .whitespacesAndNewlines)
        let icon = fields.text("icon").trimmingCharacters(in: .whitespacesAndNewlines)
        let id = fields.text("id").trimmingCharacters(in: .whitespacesAndNewlines)
        let ledger = fields.text("ledgerId").trimmingCharacters(in: .whitespacesAndNewlines)
        let category = fields.text("categoryId").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !name.isEmpty, !ledger.isEmpty, !category.isEmpty,
            let amount = fields["amount"]?.number ?? Self.decimal(fields.text("amount")),
            !amount.isNaN, amount > 0
        else { return nil }
        self.id = id
        self.name = name
        self.icon = icon.isEmpty ? "Circle" : icon
        enabled = fields["enabled"] != .bool(false)
        ledgerID = ledger
        type = fields.text("type") == "income" ? "income" : "expense"
        categoryID = category
        self.amount = amount
        schedule = AutoRecordSchedule(fields["schedule"]?.object ?? [:])
        createdAt = fields["createdAt"]?.millis ?? Int64(fields.text("createdAt")) ?? 0
        lastRunAt = fields["lastRunAt"]?.millis ?? Int64(fields.text("lastRunAt")) ?? 0
    }

    static func decimal(_ input: String) -> Decimal? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^(?:[0-9]+\.?[0-9]*|\.[0-9]+)$"#, options: .regularExpression) != nil else {
            return nil
        }
        return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
    }

    // Ambiguous IDs cannot be used as the daily transaction key. Leave them untouched.
    static func indexed(_ values: [LedgerValue]) -> [(index: Int, rule: Self)] {
        var seen = Set<String>()
        var duplicates = Set<String>()
        for item in values {
            if let id = item.object?["id"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                !seen.insert(id).inserted
            {
                duplicates.insert(id)
            }
        }
        return values.indices.compactMap { index -> (index: Int, rule: Self)? in
            guard let raw = values[index].object, let rule = Self(raw), !duplicates.contains(rule.id) else {
                return nil
            }
            return (index, rule)
        }.sorted { $0.rule.createdAt < $1.rule.createdAt }
    }
    public static func list(_ values: [LedgerValue]) -> [Self] {
        indexed(values).map { $0.rule }
    }
    // A foreground catch-up may have advanced the cursor while the editor was open.
    func matches(_ draft: Self) -> Bool {
        id == draft.id && name == draft.name && icon == draft.icon && enabled == draft.enabled
            && ledgerID == draft.ledgerID && type == draft.type && categoryID == draft.categoryID
            && amount == draft.amount && schedule == draft.schedule && createdAt == draft.createdAt
    }
}

public struct AutoRecordDraft: Sendable {
    public let original: AutoRecordRule?
    public var name: String
    public var icon: String
    public var enabled: Bool
    public var ledgerID: String
    public var type: String
    public var categoryID: String
    public var amount: String
    public var schedule: AutoRecordSchedule

    public init(_ rule: AutoRecordRule? = nil, at date: Date = .now, zone: TimeZone = .current) {
        original = rule
        name = rule?.name ?? ""
        icon = rule?.icon ?? "Clock"
        enabled = rule?.enabled ?? true
        ledgerID = rule?.ledgerID ?? ""
        type = rule?.type ?? "expense"
        categoryID = rule?.categoryID ?? ""
        amount = rule.map { NSDecimalNumber(decimal: $0.amount).stringValue } ?? ""
        schedule = rule?.schedule ?? AutoRecordSchedule()
        if rule == nil {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            schedule.weekdays = [calendar.component(.weekday, from: date) - 1]
            schedule.dayOfMonth = calendar.component(.day, from: date)
        }
    }

    func saved(over existing: Fields?, at time: Int64) throws -> Fields {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw AutoRecordIssue.name }
        guard let number = AutoRecordRule.decimal(amount.replacingOccurrences(of: ",", with: ".")),
            !number.isNaN, LedgerMath.rounded(number) > 0
        else { throw AutoRecordIssue.amount }
        var result = existing ?? [:]
        result["id"] = .string(original?.id ?? UUID().uuidString.lowercased())
        result["name"] = .string(title)
        result["icon"] = .string(icon.isEmpty ? "Clock" : icon)
        result["enabled"] = .bool(original == nil || enabled)
        result["ledgerId"] = .string(ledgerID)
        result["type"] = .string(type)
        result["categoryId"] = .string(categoryID)
        result["amount"] = .number(LedgerMath.rounded(number))
        result["schedule"] = .object(try schedule.fields(over: existing?["schedule"]?.object ?? [:]))
        if (original?.createdAt ?? 0) <= 0 { result["createdAt"] = .number(Decimal(time)) }
        return result
    }
}
