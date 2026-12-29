import Foundation

/// The settings payload remains a nested budget object with the 7.7.1 keys.
/// Unknown settings, target periods and fields survive individual control edits.
public struct LedgerBudget: Equatable, Sendable {
    public enum Target: String, CaseIterable, Sendable { case expense, income }
    public enum Edit: Sendable {
        case enabled(Bool)
        case display(LedgerMath.Period)
        case threshold(Int)
        case amount(LedgerMath.Period, Target, Decimal)
    }

    public private(set) var fields: Fields
    public var enabled: Bool { fields["enabled"]?.flag == true }
    public var display: LedgerMath.Period {
        LedgerMath.Period(rawValue: fields["displayType"]?.string ?? "") ?? .month
    }
    public var threshold: Decimal { fields["notifyThreshold"]?.number ?? 80 }

    public init(_ raw: Fields?) {
        var values = raw ?? [:]
        values["enabled"] = values["enabled"] ?? .bool(false)
        values["displayType"] = values["displayType"] ?? .string("month")
        values["notifyThreshold"] = values["notifyThreshold"] ?? .number(80)
        var targets = values["targets"]?.object ?? [:]
        for (period, amount) in [("week", 1000), ("month", 5000), ("year", 60000)] {
            var target = targets[period]?.object ?? [:]
            target["income"] = target["income"] ?? .number(0)
            target["expense"] = target["expense"] ?? .number(Decimal(amount))
            targets[period] = .object(target)
        }
        values["targets"] = .object(targets)
        fields = values
    }

    public func amount(_ period: LedgerMath.Period, _ field: Target) -> Decimal {
        fields["targets"]?.object?[period.rawValue]?.object?[field.rawValue]?.number ?? 0
    }

    public mutating func apply(_ edit: Edit) throws {
        switch edit {
        case .enabled(let enabled): fields["enabled"] = .bool(enabled)
        case .display(let period): fields["displayType"] = .string(period.rawValue)
        case .threshold(let percent):
            guard (50...100).contains(percent), percent.isMultiple(of: 5) else {
                throw LedgerFailure.invalidRecord
            }
            fields["notifyThreshold"] = .number(Decimal(percent))
        case .amount(let period, let field, let amount):
            guard !amount.isNaN else { throw LedgerFailure.invalidRecord }
            var targets = fields["targets"]?.object ?? [:]
            var target = targets[period.rawValue]?.object ?? [:]
            target[field.rawValue] = .number(amount)
            targets[period.rawValue] = .object(target)
            fields["targets"] = .object(targets)
        }
    }
}

extension LedgerDatabase {
    /// Read the latest version on the writer actor. Editing one cell must never
    /// restore a stale copy of the other five values or of any account settings.
    public func updateBudget(_ edit: LedgerBudget.Edit, at time: Int64) throws -> LedgerBudget {
        let dataset = try activeID()
        let settings = try storage.records(dataset, .settings, id: "main").first?.value["value"]?.object
        let original = settings?["budget"]?.object
        var budget = LedgerBudget(original)
        try budget.apply(edit)
        if budget.fields != original {
            try apply([LocalEdit(.settings, id: "main", changes: ["budget": .object(budget.fields)])], at: time)
        }
        return budget
    }

    /// nil explicitly clears history. Writing [] masks older settings history,
    /// including after reopening the database. This never queues a settings edit.
    public func updateSearchHistory(_ term: String?) throws -> [String] {
        let dataset = try activeID()
        var terms: [String] = []
        if let term {
            terms = try localSettings()["searchHistory"]?.array?.compactMap(\.string) ?? []
            let text = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, terms.first != text else { return terms }
            terms.removeAll { $0 == text }
            terms.insert(text, at: 0)
            terms = Array(terms.prefix(10))
        }
        let raw = String(decoding: try canonical(terms), as: UTF8.self)
        let record = SourceRecord(id: "personal-ledger-search-history", value: ["raw": .string(raw)])
        try storage.save(dataset, .preferences, record)
        return terms
    }
}
