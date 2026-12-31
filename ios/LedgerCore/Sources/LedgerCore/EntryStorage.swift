import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct EntrySave: Sendable {
    public let id: String
    public let original: Fields?
    public let fields: Fields
    public let newImages: [String: Data]
    public let confirmedRemovals: Set<String>

    public init(
        id: String, original: Fields?, fields: Fields,
        newImages: [String: Data] = [:], confirmedRemovals: Set<String> = []
    ) {
        self.id = id
        self.original = original
        self.fields = fields
        self.newImages = newImages
        self.confirmedRemovals = confirmedRemovals
    }
}

public enum EntryFailure: Error, LocalizedError {
    case duplicateKeys, soldKey, unavailableKey, invalidQuantity, missingKeys, changed, invalidAttachment
    public var errorDescription: String? {
        switch self {
        case .duplicateKeys: "同一类目中不能重复录入卡密"
        case .soldKey: "已卖出的卡密不能删除或修改"
        case .unavailableKey: "卡密已卖出或不存在，不能重复卖出"
        case .invalidQuantity: "卖出批次数量与总数量不一致"
        case .missingKeys: "请输入完整卡密"
        case .changed: "账目或分类已变更，请关闭后重新打开。"
        case .invalidAttachment: "图片读取失败，请检查后重试。"
        }
    }
}

extension LedgerDatabase {
    /// Commit metadata, original bytes, pending upload, notes and outbox together.
    /// No remote operation is started until local validation and commit succeed.
    public func saveEntry(_ entry: EntrySave, at time: Int64) throws {
        let dataset = try activeID()
        let payload = entry.fields
        let ledger = try payload.required("ledgerId")
        let category = try payload.required("categoryId")
        let removed = try storage.transaction { () -> Set<String> in
            let stored = try storage.records(dataset, .transactions, id: entry.id).first
                .map { CloudFormat.local($0.value, table: .transactions) }
            guard stored == entry.original, stored?.deleted != true,
                stored == nil || stored?["ledgerId"] == .string(ledger),
                let categoryRow = try storage.records(dataset, .categories, id: category).first,
                let book = try storage.records(dataset, .ledgers, id: ledger).first
            else { throw EntryFailure.changed }
            let trading = CloudFormat.local(book.value, table: .ledgers)["ledgerType"] == .string("trading")
            guard trading == (payload["tradeAction"]?.string != nil),
                payload["isDeleted"]?.flag != true,
                payload["amount"]?.number?.isNaN == false,
                payload["date"]?.millis != nil, payload["type"]?.string != nil
            else { throw LedgerFailure.invalidRecord }
            if trading {
                try validateTrade(
                    entry, category: CloudFormat.local(categoryRow.value, table: .categories), ledger: ledger)
            }
            let old = Set(stored?["attachments"]?.array?.compactMap(\.string) ?? [])
            guard let attachments = payload["attachments"]?.array else { throw EntryFailure.invalidAttachment }
            let keys = Set(attachments.compactMap(\.string))
            guard attachments.allSatisfy({ !($0.string ?? "").isEmpty }),
                old.subtracting(keys) == entry.confirmedRemovals,
                keys.subtracting(old) == Set(entry.newImages.keys)
            else { throw EntryFailure.invalidAttachment }
            for (key, bytes) in entry.newImages {
                try storeNewImage(bytes, key: key, dataset: dataset, time: time)
            }
            var changes = payload
            changes["createdAt"] = stored?["createdAt"] ?? .number(Decimal(time))
            changes["isDeleted"] = .bool(false)
            var edits = [LocalEdit(.transactions, id: entry.id, changes: changes)]
            if let note = payload["note"]?.string, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let settings = try storage.records(dataset, .settings, id: "main").first?.value["value"]?.object
                var history = settings?["categoryNotes"]?.object ?? [:]
                let previous = history[category]?.array ?? []
                let next: [LedgerValue] =
                    [.string(note)] + Array(previous.filter { $0 != .string(note) }.prefix(9))
                if next != previous {
                    history[category] = .array(next)
                    edits.append(LocalEdit(.settings, id: "main", changes: ["categoryNotes": .object(history)]))
                }
            }
            try writeValidated(edits, dataset: dataset, time: time)
            var orphaned = entry.confirmedRemovals
            if !orphaned.isEmpty {
                for row in try rows(.transactions) {
                    orphaned.subtract(row["attachments"]?.array?.compactMap(\.string) ?? [])
                }
                for key in orphaned {
                    try storage.run(
                        """
                        DELETE FROM records WHERE dataset=? AND collection IN ('images','pending_uploads') AND record_id=?
                        """, [.text(dataset), .text(key)])
                }
            }
            return orphaned
        }
        if !removed.isEmpty, let account = try? imageSession(dataset) {
            Task { await removeConfirmedImages(removed, dataset: dataset, account: account) }
        }
    }

    private func storeNewImage(_ data: Data, key: String, dataset: String, time: Int64) throws {
        guard UUID(uuidString: key) != nil,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetCount(source) > 0, let type = CGImageSourceGetType(source)
        else { throw EntryFailure.invalidAttachment }
        let mime = UTType(type as String)?.preferredMIMEType
        for table in [LocalTable.images, .pendingUploads] {
            guard try storage.records(dataset, table, id: key).isEmpty else { throw EntryFailure.changed }
            var metadata: Fields = ["key": .string(key)]
            if table == .images {
                metadata["size"] = .number(Decimal(data.count))
                metadata["lastAccess"] = .number(Decimal(time))
            } else {
                metadata["createdAt"] = .number(Decimal(time))
            }
            try storage.save(dataset, table, SourceRecord(id: key, value: metadata, bytes: data.count, mime: mime))
            for offset in stride(from: 0, to: data.count, by: 196608) {
                let part = data.subdata(in: offset..<min(offset + 196608, data.count))
                guard try storage.part(dataset, table, key, offset: offset, storing: part) == part else {
                    throw LedgerFailure.corrupt
                }
            }
        }
    }

    /// Same best-effort per-image removal as the original UI. Never delete a
    /// referenced key, a key belonging to a different login or a failed import.
    private func removeConfirmedImages(
        _ keys: Set<String>, dataset: String, account: (user: String, token: String)
    ) async {
        let client = URLSession(configuration: .ephemeral, delegate: NoImageRedirect(), delegateQueue: nil)
        defer { client.finishTasksAndInvalidate() }
        for key in keys {
            guard !Task.isCancelled, (try? activeID()) == dataset,
                let active = try? imageSession(dataset), active == account,
                let entries = try? rows(.transactions)
            else { return }
            guard !entries.contains(where: { $0["attachments"]?.array?.contains(.string(key)) == true }),
                var request = try? Self.imageRequest(key: key, token: account.token)
            else { continue }
            request.httpMethod = "DELETE"
            _ = try? await client.data(for: request)
        }
    }

    func validateTrade(_ entry: EntrySave, category: Fields, ledger: String, snapshot: [Fields]? = nil) throws {
        let payload = entry.fields
        let id = try payload.required("categoryId")
        let buy = payload["type"] == .string("expense")
        guard payload["tradeAction"] == .string(buy ? "buy" : "sell"),
            let quantity = payload["tradeQuantity"]?.number, quantity > 0,
            let gross = payload["tradeGrossAmount"]?.number, gross > 0,
            let rate = payload["tradeFeeRate"]?.number, rate >= 0
        else { throw LedgerFailure.invalidRecord }
        let fee = LedgerMath.rounded(gross * rate / 100)
        guard payload["tradeFeeAmount"] == .number(fee),
            payload["amount"] == .number(max(0, LedgerMath.rounded(buy ? gross + fee : gross - fee)))
        else { throw LedgerFailure.invalidRecord }
        var allocations: [String: Decimal] = [:]
        if !buy {
            for item in payload["tradeAllocations"]?.array ?? [] {
                guard let source = item.object?["buyTransactionId"]?.string,
                    let count = item.object?["quantity"]?.number, count > 0, allocations[source] == nil
                else { throw EntryFailure.invalidQuantity }
                allocations[source] = count
            }
            guard allocations.values.reduce(0, +) == quantity else { throw EntryFailure.invalidQuantity }
        }
        let cards = category["tradeItemType"] == .string("cardKey")
        if !cards {
            guard payload["tradeKeys"]?.array == nil, payload["tradeKeyAllocations"]?.array == nil else {
                throw EntryFailure.changed
            }
            return
        }
        let relevant = try (snapshot ?? rows(.transactions)).filter {
            !$0.deleted && $0["id"] != .string(entry.id) && $0["ledgerId"] == .string(ledger)
                && $0["categoryId"] == .string(id)
        }
        if buy {
            let keys = payload["tradeKeys"]?.array ?? []
            var typed: [String: String] = [:]
            var values = Set<String>()
            guard Decimal(keys.count) == quantity else { throw EntryFailure.missingKeys }
            for key in keys {
                guard let uid = key.object?["id"]?.string, !uid.isEmpty,
                    let value = key.object?["value"]?.string, !value.isEmpty,
                    typed[uid] == nil, values.insert(value).inserted
                else { throw EntryFailure.duplicateKeys }
                typed[uid] = value
            }
            for row in relevant {
                for key in row["tradeKeys"]?.array ?? [] {
                    if let value = key.object?["value"]?.string, values.contains(value) {
                        throw EntryFailure.duplicateKeys
                    }
                }
                for sold in row["tradeKeyAllocations"]?.array ?? [] {
                    guard let info = sold.object,
                        (info["buyTransactionId"] ?? info["buy_transaction_id"]) == .string(entry.id)
                    else { continue }
                    guard let key = info["keyId"]?.string ?? info["key_id"]?.string,
                        let value = typed[key], value == info["value"]?.string
                    else { throw EntryFailure.soldKey }
                }
            }
        } else {
            var counts: [String: Decimal] = [:]
            let purchases = Dictionary(
                relevant.compactMap { row -> (String, [LedgerValue])? in
                    guard let key = row["id"]?.string, let keys = row["tradeKeys"]?.array else { return nil }
                    return (key, keys)
                }, uniquingKeysWith: { first, _ in first })
            for sold in payload["tradeKeyAllocations"]?.array ?? [] {
                guard let info = sold.object, let source = info["buyTransactionId"]?.string,
                    let key = info["keyId"]?.string, let value = info["value"]?.string,
                    purchases[source]?.contains(where: { item in
                        guard let pair = item.object else { return false }
                        return
                            (pair["id"]?.string ?? pair["keyId"]?.string ?? pair["key_id"]?.string
                            ?? pair["value"]?.string) == key
                            && pair["value"]?.string == value
                    }) == true
                else { throw EntryFailure.unavailableKey }
                counts[source, default: 0] += 1
            }
            guard counts == allocations else { throw EntryFailure.invalidQuantity }
        }
    }
}
