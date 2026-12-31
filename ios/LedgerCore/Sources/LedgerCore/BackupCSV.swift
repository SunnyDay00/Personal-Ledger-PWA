import Foundation

/// The first six columns are display labels. IDs and millisecond values are
/// authoritative, including when the time zone or category name has changed.
enum BackupCSV {
    static let header =
        "Time,Category,Amount,Type,Note,Ledger,id,ledgerId,categoryId,rawType,ledgerType,ledgerDisplayCurrency,tradeAction,tradeQuantity,tradeGrossAmount,tradeFeeRate,tradeFeeAmount,tradeAllocations,tradeKeys,tradeKeyAllocations,transactionCurrencyCode,originalAmount,originalGrossAmount,exchangeRateToCny,exchangeRateUpdatedAt,exchangeRateSource,categoryBuyFeeRate,categorySellFeeRate,categoryBuyCurrency,categorySellCurrency,categoryTradeItemType,dateTs,createdAtTs,updatedAtTs,isDeleted,attachments"
    static let arrays = ["tradeAllocations", "tradeKeys", "tradeKeyAllocations", "attachments"]
    static let numbers = [
        "tradeQuantity", "tradeGrossAmount", "tradeFeeRate", "tradeFeeAmount", "originalAmount",
        "originalGrossAmount", "exchangeRateToCny", "exchangeRateUpdatedAt",
    ]
    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }

    static func encode(_ rows: [Fields], categories: [String: Fields], books: [String: Fields]) throws -> Data {
        let clock = formatter()
        let keys = header.components(separatedBy: ",")
        var result = Data(("\u{FEFF}" + header).utf8)
        for t in rows {
            guard let time = t["date"]?.millis, t["amount"]?.number != nil else {
                throw LedgerFailure.invalidRecord
            }
            let book = books[t.text("ledgerId")] ?? [:]
            let category = categories[t.text("categoryId")] ?? [:]
            let kind = book.text("ledgerType", "accounting")
            let income = t.text("type") == "income"
            let label =
                kind == "trading"
                ? (income || t.text("tradeAction") == "sell" ? "卖出" : "买入") : (income ? "收入" : "支出")
            var values: [String: String] = [
                "Time": clock.string(from: Date(timeIntervalSince1970: Double(time) / 1000)),
                "Category": category.text("name", "Unknown"), "Type": label, "Note": t.text("note"),
                "Ledger": book.text("name", "Unknown"), "rawType": t.text("type"), "ledgerType": kind,
                "ledgerDisplayCurrency": book.text("displayCurrency", "CNY"),
                "transactionCurrencyCode": t.text("currencyCode", "CNY"),
                "categoryBuyCurrency": category.text("buyCurrency", "CNY"),
                "categorySellCurrency": category.text("sellCurrency", "CNY"),
                "categoryTradeItemType": category.text("tradeItemType", "normal"),
                "isDeleted": t.deleted ? "1" : "0",
            ]
            for (outKey, source) in [
                ("Amount", "amount"), ("dateTs", "date"), ("createdAtTs", "createdAt"),
                ("updatedAtTs", "updatedAt"),
            ] {
                values[outKey] = t[source]?.number.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            }
            for key in ["buyFeeRate", "sellFeeRate"] {
                values["category" + key.prefix(1).uppercased() + String(key.dropFirst())] =
                    category[key]?.number.map { NSDecimalNumber(decimal: $0).stringValue } ?? ""
            }
            for key in numbers {
                if let number = t[key]?.number, !key.hasPrefix("trade") || number != 0 {
                    values[key] = NSDecimalNumber(decimal: number).stringValue
                }
            }
            for key in arrays {
                if let value = t[key], value != .null && value.array == nil { throw LedgerFailure.invalidRecord }
                let array = t[key]?.array ?? []
                if !array.isEmpty || key == "attachments" {
                    values[key] = String(decoding: try canonical(array), as: UTF8.self)
                }
            }
            let line = keys.map { key -> String in
                let value = values[key] ?? t.text(key)
                let force = key == "Note" || (arrays.contains(key) && t[key]?.array != nil)
                if !value.isEmpty && (force || value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }))
                {
                    return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                return value
            }.joined(separator: ",")
            result.append(contentsOf: ("\n" + line).utf8)
        }
        return result
    }

    private static func parse(_ data: Data) throws -> [[String]] {
        guard var text = String(data: data, encoding: .utf8) else { throw LedgerFailure.invalidRecord }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let first = text.prefix(while: { !$0.isNewline })
        let delimiter: Character = first.contains("\t") ? "\t" : first.contains(";") ? ";" : ","
        var rows = [[String]]()
        var fields = [String]()
        var field = ""
        var quoted = false
        var closed = false
        for character in text + "\n" {
            if quoted {
                if character == "\"" {
                    quoted = false
                    closed = true
                } else {
                    field.append(character)
                }
            } else if character == delimiter || character.isNewline {
                fields.append(field)
                field = ""
                closed = false
                if character.isNewline {
                    if fields.count > 1 || fields.first != "" { rows.append(fields) }
                    fields = []
                }
            } else if character == "\"" && (closed || field.isEmpty) {
                if closed { field.append(character) }
                quoted = true
                closed = false
            } else {
                guard !closed else { throw LedgerFailure.invalidRecord }
                field.append(character)
            }
        }
        guard !quoted else { throw LedgerFailure.invalidRecord }
        return rows
    }

    struct Row: Sendable {
        var transaction: Fields
        let category: Fields
    }

    static func decode(_ data: Data) throws -> [Fields] {
        try read(data, importTarget: nil).map(\.transaction)
    }

    static func forImport(_ data: Data, ledgerID: String) throws -> [Row] {
        let encoding: String.Encoding
        if data.starts(with: [0xff, 0xfe]) {
            encoding = .utf16LittleEndian
        } else if data.starts(with: [0xfe, 0xff]) {
            encoding = .utf16BigEndian
        } else {
            encoding = .utf8
        }
        guard let text = String(data: data, encoding: encoding) else { throw LedgerFileError.invalidFile }
        let rows = try read(Data(text.utf8), importTarget: ledgerID)
        guard !rows.isEmpty else { throw LedgerFileError.invalidFile }
        return rows
    }

    private static func read(_ data: Data, importTarget: String?) throws -> [Row] {
        let rows = try parse(data)
        guard let raw = rows.first else { throw LedgerFailure.invalidRecord }
        let headers = raw.map { $0.trimmingCharacters(in: .whitespaces) }
        let modern = headers.contains("Time") || headers.contains("dateTs")
        guard Set(headers).count == headers.count,
            importTarget != nil || (headers.contains("id") && headers.contains("ledgerId")),
            headers.contains(modern ? "Amount" : "amount"), modern || headers.contains("date")
        else {
            throw LedgerFailure.invalidRecord
        }
        let clock = formatter()
        let decoder = JSONDecoder()
        return try rows.dropFirst().map { row in
            guard row.count == headers.count else { throw LedgerFailure.invalidRecord }
            let columns = Dictionary(uniqueKeysWithValues: zip(headers, row))
            func value(_ key: String) -> String { columns[key] ?? "" }
            func numeric(_ key: String) throws -> LedgerValue {
                let field = value(key).trimmingCharacters(in: .whitespaces)
                guard let number = Decimal(string: field, locale: Locale(identifier: "en_US_POSIX")),
                    field.range(of: #"^[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?$"#, options: .regularExpression)
                        != nil
                else { throw LedgerFailure.invalidRecord }
                return .number(number)
            }
            let id = importTarget != nil && value("id").isEmpty ? UUID().uuidString.lowercased() : value("id")
            let ledger = importTarget ?? value("ledgerId")
            var type = value(modern ? "rawType" : "type")
            if importTarget != nil {
                if ["支出", "买入"].contains(type) { type = "expense" }
                if ["收入", "卖出"].contains(type) { type = "income" }
            }
            if type.isEmpty {
                if ["收入", "卖出"].contains(value("Type")) { type = "income" }
                if ["支出", "买入"].contains(value("Type")) { type = "expense" }
            }
            var stamp = Int64(value(modern ? "dateTs" : "date"))
            if stamp == nil || (importTarget != nil && stamp == 0), let time = clock.date(from: value("Time")) {
                stamp = Int64(time.timeIntervalSince1970 * 1000)
            }
            guard !id.isEmpty, !ledger.isEmpty, ["income", "expense"].contains(type), let date = stamp else {
                throw LedgerFailure.invalidRecord
            }
            let created = Int64(value(modern ? "createdAtTs" : "createdAt")) ?? date
            let updated = Int64(value(modern ? "updatedAtTs" : "updatedAt")) ?? created
            var item: Fields = [
                "id": .string(id), "ledgerId": .string(ledger), "categoryId": .string(value("categoryId")),
                "type": .string(type), "amount": try numeric(modern ? "Amount" : "amount"),
                "note": .string(value(modern ? "Note" : "note")),
                "date": .number(Decimal(date)), "createdAt": .number(Decimal(created)),
                "updatedAt": .number(Decimal(updated)),
                "isDeleted": .bool(["1", "true"].contains(value("isDeleted").lowercased())),
                "currencyCode": .string(
                    value("transactionCurrencyCode").isEmpty ? "CNY" : value("transactionCurrencyCode")),
            ]
            for key in ["tradeAction", "exchangeRateSource"] where !value(key).isEmpty {
                item[key] = .string(value(key))
            }
            for key in numbers where !value(key).isEmpty { item[key] = try numeric(key) }
            for key in arrays where !value(key).isEmpty {
                item[key] = .array(try decoder.decode([LedgerValue].self, from: Data(value(key).utf8)))
            }
            var category: Fields = [:]
            if importTarget != nil {
                let name = value("Category").trimmingCharacters(in: .whitespacesAndNewlines)
                category["name"] = .string(name.isEmpty ? value("categoryId") : name)
                for key in ["buyFeeRate", "sellFeeRate", "buyCurrency", "sellCurrency", "tradeItemType"] {
                    let field = "category" + key.prefix(1).uppercased() + String(key.dropFirst())
                    if value(field).isEmpty { continue }
                    if key.hasSuffix("Rate") {
                        category[key] = try numeric(field)
                    } else {
                        category[key] = .string(value(field))
                    }
                }
                if category["tradeItemType"] == .string("card_key") {
                    category["tradeItemType"] = .string("cardKey")
                }
            }
            return Row(transaction: item, category: category)
        }
    }
}
