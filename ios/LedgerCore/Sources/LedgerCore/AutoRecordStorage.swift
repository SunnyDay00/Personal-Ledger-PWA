import Foundation

public enum AutoRecordChange: Sendable {
    case save(AutoRecordDraft)
    case toggle(AutoRecordRule)
    case all(Bool, expected: [AutoRecordRule])
    case delete(AutoRecordRule)
}

extension LedgerDatabase {
    func validateAutoRecord(ledger: String, category: String, type: String, dataset: String) throws {
        guard let row = try storage.records(dataset, .ledgers, id: ledger).first else {
            throw AutoRecordIssue.book
        }
        let book = CloudFormat.local(row.value, table: .ledgers)
        guard !book.deleted, !book.tradeBook else { throw AutoRecordIssue.book }
        guard ["income", "expense"].contains(type),
            let row = try storage.records(dataset, .categories, id: category).first
        else { throw AutoRecordIssue.category }
        let cat = CloudFormat.local(row.value, table: .categories)
        guard !cat.deleted, cat.text("ledgerId") == ledger, cat.text("type") == type else {
            throw AutoRecordIssue.category
        }
    }

    /// The rule list stays inside settings.main. Never replace another rule or move a cursor backwards.
    @discardableResult
    public func changeAutoRecords(_ action: AutoRecordChange, at time: Int64) throws -> Bool {
        let dataset = try activeID()
        return try storage.transaction {
            try Task.checkCancellation()
            let settings = try rawSettings(dataset)
            let rawRules = settings["autoRecords"] ?? .null
            guard rawRules == .null || rawRules.array != nil else { throw AutoRecordIssue.changed }
            var values = rawRules.array ?? []
            let existing = AutoRecordRule.indexed(values)
            let before = values
            func locate(_ expected: AutoRecordRule) throws -> Int {
                guard let index = existing.first(where: { $0.rule.matches(expected) })?.index else {
                    throw AutoRecordIssue.changed
                }
                return index
            }
            func revision(_ old: Fields) throws -> LedgerValue {
                guard old.updated < Int64.max else { throw LedgerFailure.invalidRecord }
                return .number(Decimal(max(time, old.updated + 1)))
            }
            func toggle(_ index: Int, _ on: Bool) throws {
                guard var rule = values[index].object else { throw AutoRecordIssue.changed }
                rule["enabled"] = .bool(on)
                rule["updatedAt"] = try revision(rule)
                values[index] = .object(rule)
            }
            switch action {
            case .save(let draft):
                let index = try draft.original.map { try locate($0) }
                let raw = index.flatMap { values[$0].object }
                try validateAutoRecord(
                    ledger: draft.ledgerID, category: draft.categoryID, type: draft.type, dataset: dataset)
                var rule = try draft.saved(over: raw, at: time)
                rule["updatedAt"] = try revision(raw ?? [:])
                if let index {
                    values[index] = .object(rule)
                } else {
                    guard !values.contains(where: { $0.object?["id"] == rule["id"] }) else {
                        throw AutoRecordIssue.changed
                    }
                    values.append(.object(rule))
                }
            case .toggle(let original):
                try toggle(locate(original), !original.enabled)
            case .all(let on, let expected):
                guard existing.count == expected.count,
                    zip(existing, expected).allSatisfy({ $0.0.rule.matches($0.1) })
                else { throw AutoRecordIssue.changed }
                for pair in existing where pair.rule.enabled != on { try toggle(pair.index, on) }
            case .delete(let original):
                values.remove(at: try locate(original))
            }
            guard values != before else { return false }
            try Task.checkCancellation()
            try writeValidated(
                [LocalEdit(.settings, id: "main", changes: ["autoRecords": .array(values)])],
                dataset: dataset, time: time, logOperations: false)
            return true
        }
    }
}

public struct AutoRecordRun: Sendable, Equatable {
    public var added = 0
    public var advanced = 0
    public init() {}
}
