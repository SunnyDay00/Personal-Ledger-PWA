import Foundation

/// Only fields used by the original history card are sent to the view.
public struct LedgerOperation: Sendable, Equatable, Identifiable {
    public let id: String
    public let type: String
    public let timestamp: Int64?
    public let text: String

    init(_ row: SourceRecord) {
        id = row.id
        type = row.value.text("type")
        timestamp = row.value["timestamp"]?.millis ?? Int64(row.value.text("timestamp"))
        let details = row.value.text("details")
        text = details.isEmpty ? row.value.text("targetId") : details
    }
}

extension LedgerDatabase {
    public func operationHistory() throws -> [LedgerOperation] {
        try Task.checkCancellation()
        let records = try storage.records(activeID(), .operationLogs)
        try Task.checkCancellation()
        // IndexedDB orderBy('timestamp').reverse() also reverses the primary key at equal times.
        return records.map(LedgerOperation.init).sorted { a, b in
            if a.timestamp == b.timestamp { return b.id.utf16.lexicographicallyPrecedes(a.id.utf16) }
            return (a.timestamp ?? .min) > (b.timestamp ?? .min)
        }
    }

    /// Called only inside the same transaction as the corresponding user action.
    func recordOperation(
        _ type: String, ledger: String, target: String, details: String?, at time: Int64, dataset: String
    ) throws {
        let key = UUID().uuidString
        var data: Fields = [
            "id": .string(key), "ledgerId": .string(ledger), "timestamp": .number(Decimal(time)),
            "type": .string(type), "targetId": .string(target),
        ]
        if let details { data["details"] = .string(details) }
        try storage.save(dataset, .operationLogs, SourceRecord(id: key, value: data))
    }

    func recordEdit(_ edit: LocalEdit, old: Fields, new: Fields, at time: Int64, dataset: String) throws {
        // An internal settings patch (including categoryNotes) isn't a separate ledger action.
        guard edit.table != .settings else { return }
        let ledger = edit.table == .ledgers ? edit.id : new.text("ledgerId", "System")
        let type: String
        if new.deleted {
            type = "delete"
        } else if edit.table == .transactions && old.deleted {
            type = "restore"
        } else {
            type = old.isEmpty ? "add" : "edit"
        }

        var details: String?
        switch edit.table {
        case .transactions:
            if type == "restore" {
                details = "撤回删除"
            } else if let value = new["amount"]?.number {
                let amount = NSDecimalNumber(decimal: value).stringValue
                if type == "delete" {
                    details = "Delete \(amount)"
                } else if type == "edit" {
                    details = "Update amount \(amount)"
                } else {
                    let income = new.text("type") == "income"
                    let trading = new.text("tradeAction") == "buy" || new.text("tradeAction") == "sell"
                    let label = trading ? (income ? "卖出" : "买入") : (income ? "收入" : "支出")
                    details = "Add \(label) \(amount)"
                }
            }
        case .ledgers:
            let prefix = new.deleted ? "删除账本：" : (old.isEmpty ? "Created ledger: " : "编辑账本：")
            details = prefix + old.text("name", new.text("name"))
        case .categories:
            let category = new.text("type")
            let kind = category == "trade" ? "类目" : (category == "income" ? "收入" : "支出")
            let prefix = new.deleted ? "删除分类：" : (old.isEmpty ? "新增\(kind)分类：" : "编辑分类：")
            details = prefix + old.text("name", new.text("name"))
        default: break
        }
        try recordOperation(type, ledger: ledger, target: edit.id, details: details, at: time, dataset: dataset)
    }

    func recordBatch(_ originals: [Fields], changes: Fields, at time: Int64, dataset: String) throws {
        guard let first = originals.first else { throw LedgerFailure.invalidRecord }
        let type: String
        let details: String
        if changes["isDeleted"]?.flag == true {
            type = "delete"
            details = "批量删除 \(originals.count) 条"
        } else if first.deleted {
            type = "restore"
            details = "撤回批量删除 \(originals.count) 条"
        } else {
            type = "edit"
            details = "Batch update \(originals.count) items"
        }
        try recordOperation(
            type, ledger: first.text("ledgerId"), target: "batch", details: details, at: time, dataset: dataset)
    }
}
