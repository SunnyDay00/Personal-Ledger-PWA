import Foundation

public struct LedgerShortcut: Identifiable, Equatable, Sendable {
    public static let limit = 4
    public let id: String
    public let title: String
    public let ledgerID: String
    public let type: String
    public let order: Int
    public let updatedAt: Int64?

    public static func label(_ ledger: Fields?, type: String) -> String {
        if ledger?.tradeBook == true { return type == "income" ? "卖出" : "买入" }
        return type == "income" ? "收入" : "支出"
    }

    public static func defaultTitle(_ ledger: Fields?, type: String) -> String {
        let name = ledger?.text("name") ?? ""
        return "\(name.isEmpty ? "账本" : name) \(label(ledger, type: type))"
    }

    public static func list(_ values: [LedgerValue]) -> [Self] {
        indexed(values).map { $0.item }
    }

    // The offset breaks ties in legacy data. A missing ID must stay stable between
    // reading the view and re-reading the same settings inside a write transaction.
    fileprivate static func indexed(_ values: [LedgerValue]) -> [(item: Self, fields: Fields)] {
        var rows: [(rank: Decimal, offset: Int, id: String, book: String, fields: Fields)] = []
        for (index, value) in values.enumerated() {
            guard let row = value.object else { continue }
            let raw = row.text("id")
            let id = (raw.isEmpty ? "quick_legacy_\(index)" : raw).trimmingCharacters(in: .whitespacesAndNewlines)
            let book = row.text("ledgerId").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !book.isEmpty else { continue }
            let rank = row.text("order").trimmingCharacters(in: .whitespacesAndNewlines)
            let number = row["order"]?.number ?? Double(rank).flatMap { $0.isFinite ? Decimal($0) : nil }
            rows.append((number ?? Decimal(index), index, id, book, row))
        }
        rows.sort { $0.rank == $1.rank ? $0.offset < $1.offset : $0.rank < $1.rank }
        return rows.prefix(limit).enumerated().map { position, row in
            let fields = row.fields
            let item = Self(
                id: row.id, title: fields.text("title").trimmingCharacters(in: .whitespacesAndNewlines),
                ledgerID: row.book, type: fields.text("type") == "income" ? "income" : "expense",
                order: position, updatedAt: fields["updatedAt"]?.millis ?? Int64(fields.text("updatedAt")))
            return (item, fields)
        }
    }
}

public enum ShortcutChange: Sendable {
    case save(id: String?, title: String, ledgerID: String, type: String)
    case move(id: String, delta: Int)
    case delete(id: String)
}

public enum ShortcutIssue: Error, Equatable, Sendable, LocalizedError {
    case changed, limit, book, invalid
    public var errorDescription: String? {
        switch self {
        case .changed: "快捷方式已变化，请重新操作"
        case .limit: "最多只能添加 4 个快捷方式"
        case .book: "请选择账本"
        case .invalid: "快捷方式数据异常，未覆盖原设置"
        }
    }
}

extension LedgerDatabase {
    /// Only patch the existing settings key. Re-read the current rows to retain
    /// extension fields added by a newer client, even on moves and repairs.
    public func changeShortcuts(_ change: ShortcutChange, expected: [LedgerShortcut], at time: Int64) throws {
        let dataset = try activeID()
        try storage.transaction {
            try Task.checkCancellation()
            let raw = try rawSettings(dataset)["homeQuickActions"] ?? .null
            guard raw == .null || raw.array != nil else { throw ShortcutIssue.invalid }
            let values = raw.array ?? []
            let pairs = LedgerShortcut.indexed(values)
            guard pairs.count == values.count, Set(pairs.map { $0.item.id }).count == pairs.count else {
                throw ShortcutIssue.invalid
            }
            guard pairs.map({ $0.item }) == expected else { throw ShortcutIssue.changed }
            var rows = pairs.map { pair in
                var row = pair.fields
                row["id"] = .string(pair.item.id)
                row["ledgerId"] = .string(pair.item.ledgerID)
                row["type"] = .string(pair.item.type)
                row["title"] = .string(pair.item.title)
                if let stamp = pair.item.updatedAt { row["updatedAt"] = .number(Decimal(stamp)) }
                return row
            }
            func index(_ id: String) throws -> Int {
                guard let position = expected.firstIndex(where: { $0.id == id }) else {
                    throw ShortcutIssue.changed
                }
                return position
            }
            func revision(_ row: Fields) throws -> LedgerValue {
                guard row.updated < Int64.max else { throw ShortcutIssue.invalid }
                return .number(Decimal(max(time, row.updated + 1)))
            }
            switch change {
            case .save(let id, let title, let ledgerID, let type):
                guard id != nil || rows.count < LedgerShortcut.limit else { throw ShortcutIssue.limit }
                guard type == "income" || type == "expense" else { throw ShortcutIssue.invalid }
                guard let record = try storage.records(dataset, .ledgers, id: ledgerID).first else {
                    throw ShortcutIssue.book
                }
                let book = CloudFormat.local(record.value, table: .ledgers)
                guard !book.deleted else { throw ShortcutIssue.book }
                let position = try id.map(index)
                var row = position.map { rows[$0] } ?? [:]
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                row["id"] = .string(id ?? UUID().uuidString)
                row["title"] = .string(trimmed.isEmpty ? LedgerShortcut.defaultTitle(book, type: type) : trimmed)
                row["ledgerId"] = .string(ledgerID)
                row["type"] = .string(type)
                row["updatedAt"] = try revision(row)
                if let position { rows[position] = row } else { rows.append(row) }
            case .move(let id, let delta):
                let from = try index(id)
                guard delta == -1 || delta == 1, rows.indices.contains(from + delta) else {
                    throw ShortcutIssue.changed
                }
                rows.swapAt(from, from + delta)
                for i in rows.indices { rows[i]["updatedAt"] = try revision(rows[i]) }
            case .delete(let id):
                rows.remove(at: try index(id))
            }
            for i in rows.indices { rows[i]["order"] = .count(i) }
            try Task.checkCancellation()
            try writeValidated(
                [LocalEdit(.settings, id: "main", changes: ["homeQuickActions": .records(rows)])],
                dataset: dataset, time: time, logOperations: false)
        }
    }
}
