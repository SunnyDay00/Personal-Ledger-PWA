import CryptoKit
import Foundation

public struct LedgerImportResult: Equatable, Sendable {
    public let added: Int
    public let skipped: Int
    public let categories: Int
}

/// Transaction IDs are global primary keys. Use a repeatable destination ID
/// for a collision with another book, including references from later files.
private struct ImportIDs {
    let target: String
    let owners: [String: String]

    init(_ existing: [Fields], target: String) {
        self.target = target
        owners = Dictionary(
            existing.map { ($0.text("id"), $0.text("ledgerId")) }, uniquingKeysWith: { first, _ in first })
    }

    func destination(_ source: String) throws -> String {
        guard let owner = owners[source], owner != target else { return source }
        let input = try canonical(["csv", target, source])
        let mapped = SHA256.hash(data: input).prefix(16).map { String(format: "%02x", $0) }.joined()
        if let other = owners[mapped], other != target { throw LedgerFileError.duplicateID }
        return mapped
    }

    func allocation(_ item: LedgerValue) throws -> Fields {
        guard var record = item.object,
            let old = record["buyTransactionId"]?.string ?? record["buy_transaction_id"]?.string
                ?? record["id"]?.string,
            !old.isEmpty
        else { throw LedgerFileError.missingLot }
        record["buyTransactionId"] = .string(try destination(old))
        record["buy_transaction_id"] = nil
        return record
    }
}

private struct ImportCategories {
    let target: String
    let trading: Bool
    var existing: [String: Fields] = [:]
    var orders: [String: Int] = [:]
    var additions: [LocalEdit] = []

    init(_ rows: [Fields], ledger: Fields) throws {
        target = try ledger.required("id")
        trading = ledger.tradeBook
        for item in rows where !item.deleted {
            let type = item.text("type")
            let order = item["order"]?.millis ?? 0
            guard order < Int64.max - 1 else { throw LedgerFailure.invalidRecord }
            orders[type] = max(orders[type] ?? 0, Int(order) + 1)
            if item.text("ledgerId") == target {
                for key in [item.text("name"), item.text("id")] where !key.isEmpty {
                    if existing[type + ":" + key] == nil { existing[type + ":" + key] = item }
                }
            }
        }
    }

    mutating func resolve(_ record: BackupCSV.Row) throws -> Fields {
        let source = record.category
        let tx = record.transaction
        let type = trading ? "trade" : tx.text("type")
        let raw = source.text("name").trimmingCharacters(in: .whitespacesAndNewlines)
        let name = raw.isEmpty ? "Other" : raw
        let key = type + ":" + name
        let cards =
            source.text("tradeItemType") == "cardKey" || !(tx["tradeKeys"]?.array ?? []).isEmpty
            || !(tx["tradeKeyAllocations"]?.array ?? []).isEmpty
        if let matched = existing[key] {
            if trading && cards && matched.text("tradeItemType") != "cardKey" {
                throw LedgerFileError.incompatibleCategory
            }
            return matched
        }
        let id = UUID().uuidString.lowercased()
        let order = orders[type] ?? 0
        guard order < Int.max else { throw LedgerFailure.invalidRecord }
        var item: Fields = [
            "id": .string(id), "ledgerId": .string(target), "name": .string(name), "type": .string(type),
            "icon": .string("Circle"), "isCustom": .bool(true), "isDeleted": .bool(false), "order": .count(order),
        ]
        for side in ["buy", "sell"] {
            let rate = source[side + "FeeRate"]?.number ?? 0
            guard rate >= 0 else { throw LedgerFailure.invalidRecord }
            item[side + "FeeRate"] = .number(rate)
            if trading {
                let code = source.text(side + "Currency", "CNY").uppercased()
                item[side + "Currency"] = .string(LedgerCurrencies.names[code] == nil ? "CNY" : code)
            }
        }
        if trading { item["tradeItemType"] = .string(cards ? "cardKey" : "normal") }
        existing[key] = item
        orders[type] = order + 1
        additions.append(LocalEdit(.categories, id: id, changes: item))
        return item
    }
}

private enum ImportTrade {
    static func prepare(_ tx: inout Fields, category: Fields, ids: ImportIDs) throws {
        let buy = tx.text("type") == "expense"
        let cards = category.text("tradeItemType") == "cardKey"
        let gross = tx["tradeGrossAmount"]?.number ?? tx["amount"]?.number ?? 0
        let quantity = tx["tradeQuantity"]?.number ?? 1
        let rate = tx["tradeFeeRate"]?.number ?? 0
        guard gross > 0, quantity > 0, rate >= 0 else { throw LedgerFailure.invalidRecord }
        let fee = LedgerMath.rounded(gross * rate / 100)
        tx["tradeAction"] = .string(buy ? "buy" : "sell")
        tx["tradeQuantity"] = .number(quantity)
        tx["tradeGrossAmount"] = .number(gross)
        tx["tradeFeeRate"] = .number(rate)
        tx["tradeFeeAmount"] = .number(fee)
        tx["amount"] = .number(max(0, LedgerMath.rounded(buy ? gross + fee : gross - fee)))
        if buy {
            tx["tradeAllocations"] = nil
            tx["tradeKeyAllocations"] = nil
            if !cards { tx["tradeKeys"] = nil }
            return
        }
        tx["tradeKeys"] = nil
        if cards {
            var counts: [String: Int] = [:]
            let sold = try (tx["tradeKeyAllocations"]?.array ?? []).map { value -> Fields in
                var row = try ids.allocation(value)
                counts[try row.required("buyTransactionId"), default: 0] += 1
                row["keyId"] = row["keyId"] ?? row["key_id"]
                row["key_id"] = nil
                return row
            }
            guard !sold.isEmpty else { throw EntryFailure.missingKeys }
            tx["tradeKeyAllocations"] = .records(sold)
            tx["tradeAllocations"] = .records(
                counts.keys.sorted().map {
                    ["buyTransactionId": .string($0), "quantity": .count(counts[$0] ?? 0)]
                })
        } else {
            tx["tradeKeyAllocations"] = nil
            let refs = try (tx["tradeAllocations"]?.array ?? []).map { try ids.allocation($0) }
            tx["tradeAllocations"] = refs.isEmpty ? nil : .records(refs)
        }
    }
}

extension LedgerDatabase {
    /// Manual imports have a user-selected target. WebDAV merges keep their
    /// own ledger IDs and are handled separately in mergeBackup.
    public func importLedgerCSV(_ data: Data, into ledger: Fields, at time: Int64) throws -> LedgerImportResult {
        try Task.checkCancellation()
        let dataset = try activeID()
        let target = try checkedBook(ledger, dataset: dataset)
        let records = try BackupCSV.forImport(data, ledgerID: target)
        try Task.checkCancellation()
        let previous = try rows(.transactions)
        let ids = ImportIDs(previous, target: target)
        var catalog = try ImportCategories(rows(.categories), ledger: ledger)
        var transactions: [LocalEdit] = []
        var validate: [(EntrySave, Fields)] = []
        var seen = Set<String>()
        let originalNotes = try rawSettings(dataset)["categoryNotes"]?.object ?? [:]
        var notes = originalNotes
        for row in records where !row.transaction.deleted {
            try Task.checkCancellation()
            var tx = row.transaction
            let id = try ids.destination(tx.required("id"))
            if ids.owners[id] != nil { continue }
            guard seen.insert(id).inserted else { throw LedgerFileError.duplicateID }
            let category = try catalog.resolve(row)
            let categoryID = try category.required("id")
            tx["id"] = .string(id)
            tx["ledgerId"] = .string(target)
            tx["categoryId"] = .string(categoryID)
            tx["isDeleted"] = .bool(false)
            let attachments = tx["attachments"]?.array ?? []
            guard attachments.allSatisfy({ !($0.string ?? "").isEmpty }) else {
                throw EntryFailure.invalidAttachment
            }
            tx["attachments"] = .array(attachments)
            if ledger.tradeBook {
                try ImportTrade.prepare(&tx, category: category, ids: ids)
                if category.text("tradeItemType") == "cardKey" || tx["tradeAllocations"]?.array != nil {
                    validate.append((EntrySave(id: id, original: nil, fields: tx), category))
                }
            } else {
                for field in tx.keys.filter({ $0.hasPrefix("trade") }) { tx[field] = nil }
            }
            let note = tx.text("note")
            if !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let older = notes[categoryID]?.array ?? []
                notes[categoryID] = .array([.string(note)] + Array(older.filter { $0 != .string(note) }.prefix(9)))
            }
            transactions.append(LocalEdit(.transactions, id: id, changes: tx))
        }
        let result = LedgerImportResult(
            added: transactions.count, skipped: records.count - transactions.count,
            categories: catalog.additions.count)
        guard !transactions.isEmpty else { return result }
        var edits = catalog.additions + transactions
        if notes != originalNotes {
            edits.append(LocalEdit(.settings, id: "main", changes: ["categoryNotes": .object(notes)]))
        }
        try storage.transaction {
            try Task.checkCancellation()
            try writeValidated(edits, dataset: dataset, time: time)
            if !validate.isEmpty {
                let snapshot = previous.filter { $0.text("ledgerId") == target } + transactions.map(\.changes)
                for (entry, category) in validate {
                    try Task.checkCancellation()
                    try validateTrade(entry, category: category, ledger: target, snapshot: snapshot)
                }
            }
            try Task.checkCancellation()
        }
        return result
    }
}
