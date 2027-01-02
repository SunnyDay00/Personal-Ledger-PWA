import Foundation

/// The existing account transport is a separate boundary. This codec never
/// performs I/O. Only explicit 7.7.1 fields can leave the local model.
public enum CloudFormat {
    static let settingsKeys: Set<String> = [
        "themeMode", "customThemeColor", "enableAnimations", "enableSound", "enableHaptics",
        "hapticStrength", "fontContrast", "webdavUrl", "webdavUser", "webdavPass",
        "enableCloudSync", "backupReminderDays", "backupAutoEnabled", "backupIntervalDays",
        "syncDebounceSeconds", "versionCheckIntervalFg", "versionCheckIntervalBg",
        "budget", "keypadHeight", "categoryRows", "categoryGroupVisibility", "imageCacheLimit",
        "categoryNotes", "exportStartDate", "exportEndDate", "defaultLedgerId",
        "homeQuickActions", "autoRecords", "aiConfig",
    ]

    private static let fields: [LocalTable: [String]] = [
        .ledgers: [
            "id", "name", "theme_color", "ledger_type", "display_currency", "created_at", "updated_at",
            "is_deleted",
        ],
        .categories: [
            "id", "ledger_id", "name", "icon", "type", "trade_item_type", "buy_fee_rate",
            "sell_fee_rate", "buy_currency", "sell_currency", "order", "is_custom", "updated_at", "is_deleted",
        ],
        .categoryGroups: ["id", "ledger_id", "name", "category_ids", "order", "updated_at", "is_deleted"],
        .transactions: [
            "id", "ledger_id", "amount", "type", "category_id", "trade_action", "trade_quantity",
            "trade_gross_amount", "trade_fee_rate", "trade_fee_amount", "trade_allocations", "trade_keys",
            "trade_key_allocations", "currency_code", "original_amount", "original_gross_amount",
            "exchange_rate_to_cny", "exchange_rate_updated_at", "exchange_rate_source", "date", "note",
            "attachments", "created_at", "updated_at", "is_deleted",
        ],
    ]
    private static let lists: Set<String> = [
        "attachments", "categoryIds", "tradeAllocations", "tradeKeys", "tradeKeyAllocations",
    ]
    private static func field(_ key: String) -> String {
        let pieces = key.split(separator: "_")
        return String(pieces[0]) + pieces.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    public static func local(_ record: Fields, table: LocalTable) -> Fields {
        var output = record
        for wireKey in fields[table] ?? [] {
            let key = field(wireKey)
            if key != wireKey, let value = output.removeValue(forKey: wireKey), output[key] == nil {
                output[key] = value
            }
            // Older D1 responses encode some arrays as JSON text.
            if lists.contains(key), let text = output[key]?.string,
                let list = try? JSONDecoder().decode([LedgerValue].self, from: Data(text.utf8))
            {
                output[key] = .array(list)
            }
        }
        return output
    }

    /// Project an already validated entity, without renaming nested JSON,
    /// adding schema columns, or encoding arrays twice.
    public static func wire(_ record: Fields, table: LocalTable, revision: Int64) throws -> Fields {
        if table == .settings {
            guard record["key"] == .string("main"), let value = record["value"]?.object else {
                throw LedgerFailure.invalidRecord
            }
            return [
                "data": .object(value.filter { settingsKeys.contains($0.key) }),
                "updated_at": .number(Decimal(revision)),
            ]
        }
        guard let allowed = fields[table] else { throw LedgerFailure.unsupportedFormat }
        let local = local(record, table: table)
        _ = try local.required("id")
        if table != .ledgers { _ = try local.required("ledgerId") }
        var payload: Fields = [:]
        for wire in allowed {
            let name = field(wire)
            let value = local[name]
            if lists.contains(name), let value, value != .null, value.array == nil {
                throw LedgerFailure.invalidRecord
            }
            switch wire {
            case "updated_at": payload[wire] = .number(Decimal(revision))
            case "created_at": payload[wire] = value ?? local["date"] ?? .number(Decimal(revision))
            case "is_deleted", "is_custom": payload[wire] = .bool(value?.flag ?? false)
            case "attachments", "category_ids": payload[wire] = .array(value?.array ?? [])
            case "display_currency", "currency_code", "buy_currency", "sell_currency":
                payload[wire] = value ?? .string("CNY")
            case "ledger_type": payload[wire] = value ?? .string("accounting")
            case "trade_item_type": payload[wire] = value ?? .string("normal")
            case "buy_fee_rate", "sell_fee_rate", "order": payload[wire] = value ?? .number(0)
            case "note": payload[wire] = value ?? .string("")
            case "trade_quantity", "trade_gross_amount", "trade_fee_rate", "trade_fee_amount",
                "original_amount", "original_gross_amount", "exchange_rate_to_cny", "exchange_rate_updated_at":
                payload[wire] = value?.number == 0 ? .null : (value ?? .null)
            default: payload[wire] = value ?? .null
            }
        }
        return payload
    }

    public static func shouldApply(_ remote: Fields, over local: Fields?) -> Bool {
        guard let local else { return true }
        return remote.updated > local.updated
            || (remote.updated == local.updated && remote.deleted && !local.deleted)
    }

    /// Never acknowledge an edit made after the upload snapshot was taken.
    public static func confirmed(_ queue: Fields, by response: Fields) -> Bool {
        confirmed(queue, by: receipts(response))
    }
    struct Receipt: Hashable, Sendable {
        let kind: String
        let id: String
        let revision: Int64
    }
    static func confirmed(_ queue: Fields, by receipts: Set<Receipt>) -> Bool {
        guard let kind = queue["entityType"]?.string, let id = queue["entityId"]?.string,
            let revision = queue["updatedAt"]?.millis
        else { return false }
        return receipts.contains(Receipt(kind: kind, id: id, revision: revision))
    }
    /// Build the index once, including for a full first upload with thousands of rows.
    static func receipts(_ response: Fields) -> Set<Receipt> {
        var result = Set<Receipt>()
        forEachReceipt(response) { receipt, _, _ in result.insert(receipt) }
        return result
    }

    static func forEachReceipt(
        _ response: Fields, _ visit: (Receipt, Bool, Fields) -> Void
    ) {
        let aliases = [
            "ledger": "ledger", "ledgers": "ledger", "category": "category", "categories": "category",
            "categoryGroup": "categoryGroup", "groups": "categoryGroup", "group": "categoryGroup",
            "transaction": "transaction", "transactions": "transaction", "settings": "settings",
            "setting": "settings",
        ]
        for result in ["accepted", "superseded"] {
            let items = response[result]?.array ?? response["results"]?.object?[result]?.array ?? []
            for item in items {
                guard let data = item.object, let name = data["entityType"]?.string,
                    let kind = aliases[name], let revision = data["updatedAt"]?.millis
                else { continue }
                guard let id = data["id"]?.string ?? (kind == "settings" ? "main" : nil),
                    !id.isEmpty, kind != "settings" || id == "main"
                else { continue }
                visit(Receipt(kind: kind, id: id, revision: revision), result == "superseded", data)
            }
        }
    }
}
