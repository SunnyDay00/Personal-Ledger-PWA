import Foundation

enum Exchange {
    typealias Object = [String:Any]
    static func object(_ value: some Encodable) throws -> Object {
        guard let result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? Object else { throw LedgerError("对象格式不正确") }
        return result
    }
    static func validate(_ value: Snapshot) throws {
        func unique<T: Identifiable>(_ rows: [T]) throws where T.ID == String {
            guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({ !$0.id.isEmpty }) else { throw LedgerError("数据包含重复或空编号，已停止导入") }
        }
        let limit: Stamp = 253_402_300_800_000
        func timestamps<T:Record>(_ rows:[T]) -> Bool {
            rows.allSatisfy { (0..<limit).contains($0.updatedAt ?? 0) }
        }
        guard timestamps(value.ledgers), timestamps(value.categories), timestamps(value.categoryGroups),
              timestamps(value.transactions), (0..<limit).contains(value.settings.settingsUpdatedAt ?? 0),
              (0..<limit).contains(value.settings.lastBackupTime ?? 0),
              value.ledgers.allSatisfy({ (0..<limit).contains($0.createdAt) }),
              (value.settings.autoRecords ?? []).allSatisfy({ ["daily","weekly","monthly"].contains($0.schedule.kind) }) else {
            throw LedgerError("无效的时间戳或自动记账周期")
        }
        try unique(value.ledgers)
        try unique(value.categories)
        try unique(value.transactions)
        try unique(value.categoryGroups)
        try unique(value.settings.autoRecords ?? [])
        try unique(value.settings.homeQuickActions ?? [])
        guard value.transactions.allSatisfy({ !$0.active || ($0.amount >= 0 && $0.date > -62_135_596_800_000 && $0.date < 253_402_300_800_000) }) else { throw LedgerError("存在无效日期或金额") }
    }
    static func read(_ data: Data, cloud: Bool = false) throws -> Snapshot {
        guard var raw = try JSONSerialization.jsonObject(with: data) as? Object,
              raw["ledgers"] is [Object], raw["transactions"] is [Object], raw["categories"] is [Object] else { throw LedgerError("请选择完整的个人记账本 JSON 文件") }
        if cloud {
            raw["categoryGroups"] = raw["groups"]
            let wrapper = raw["settings"] as? Object
            var prefs = wrapper?["data"] as? Object ?? [:]
            if let json = wrapper?["data"] as? String {
                prefs = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object ?? [:]
            }
            prefs["settingsUpdatedAt"] = wrapper?["updated_at"]
            raw["settings"] = prefs
        }
        if !(raw["settings"] is Object) { raw["settings"] = Object() }
        if raw["currentLedgerId"] == nil { raw["currentLedgerId"] = "" }
        let names = ["ledgerId","categoryId","categoryIds","createdAt","updatedAt","themeColor","ledgerType","displayCurrency","tradeItemType","buyFeeRate","sellFeeRate","buyCurrency","sellCurrency","isCustom","isDeleted","tradeAction","tradeQuantity","tradeGrossAmount","tradeFeeRate","tradeFeeAmount","tradeAllocations","tradeKeys","tradeKeyAllocations","currencyCode","originalAmount","originalGrossAmount","exchangeRateToCny","exchangeRateUpdatedAt","exchangeRateSource"]
        var aliases: [String:String] = [:]
        for name in names {
            aliases[name.map { $0.isUppercase ? "_" + $0.lowercased() : String($0) }.joined()] = name
        }
        for table in ["ledgers","categories","categoryGroups","transactions"] {
            var rows = raw[table] as? [Object] ?? []
            for i in rows.indices {
                var row = rows[i]
                if cloud {
                    for (key, value) in rows[i] {
                        if let name = aliases[key] { row[name] = value }
                    }
                }
                for key in ["isDeleted","isCustom"] {
                    if let n = row[key] as? NSNumber { row[key] = n.boolValue }
                }
                for key in ["attachments","categoryIds","tradeAllocations","tradeKeys","tradeKeyAllocations"] {
                    if let json = row[key] as? String {
                        row[key] = try JSONSerialization.jsonObject(with: Data(json.utf8))
                    }
                }
                if table == "transactions" {
                    row["attachments"] = row["attachments"] as? [String] ?? []
                    row["note"] = row["note"] as? String ?? ""
                    row["createdAt"] = row["createdAt"] as? NSNumber ?? row["date"]
                }
                if table == "ledgers" { row["themeColor"] = row["themeColor"] as? String ?? "#007AFF" }
                if table == "categories" { row["icon"] = row["icon"] as? String ?? "Circle" }
                if table == "categories" || table == "categoryGroups" { row["order"] = row["order"] as? NSNumber ?? i }
                rows[i] = row
            }
            raw[table] = rows
        }
        var value = try JSONDecoder().decode(Snapshot.self, from: JSONSerialization.data(withJSONObject: raw))
        // D1 REAL and Foundation NSNumber can round-trip 5.33 as 5.3300000000000001.
        // Quantize only monetary columns. Units and FX rates have independent precision.
        for index in value.transactions.indices {
            var item = value.transactions[index]
            item.amount = item.amount.rounded()
            item.tradeFeeAmount = item.tradeFeeAmount?.rounded()
            item.tradeGrossAmount = item.tradeGrossAmount?.rounded()
            item.originalAmount = item.originalAmount?.rounded()
            item.originalGrossAmount = item.originalGrossAmount?.rounded()
            item.tradeQuantity = item.tradeQuantity?.rounded(10)
            value.transactions[index] = item
        }
        try validate(value)
        value.selectValidBook()
        return value
    }
    static func csv(_ value: Snapshot, entries: [Entry]) throws -> Data {
        let headers = "Time,Category,Amount,Type,Note,Ledger,id,ledgerId,categoryId,rawType,ledgerType,ledgerDisplayCurrency,tradeAction,tradeQuantity,tradeGrossAmount,tradeFeeRate,tradeFeeAmount,tradeAllocations,tradeKeys,tradeKeyAllocations,transactionCurrencyCode,originalAmount,originalGrossAmount,exchangeRateToCny,exchangeRateUpdatedAt,exchangeRateSource,categoryBuyFeeRate,categorySellFeeRate,categoryBuyCurrency,categorySellCurrency,categoryTradeItemType,dateTs,createdAtTs,updatedAtTs,isDeleted,attachments"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let keys = headers.components(separatedBy: ",")
        var lines = ["\u{feff}" + headers]
        let cats = Dictionary(uniqueKeysWithValues: value.categories.map { ($0.id, $0) })
        let books = Dictionary(uniqueKeysWithValues: value.ledgers.map { ($0.id, $0) })
        for item in entries {
            let book = books[item.ledgerId], cat = cats[item.categoryId]
            var row = try object(item)
            row["Time"] = formatter.string(from:item.time)
            row["Category"] = cat?.name
            row["Amount"] = item.amount.rounded().text
            row["Type"] = book?.trading == true ? (item.income ? "卖出" : "买入") : (item.income ? "收入" : "支出")
            row["Note"] = item.note
            row["Ledger"] = book?.name
            row["rawType"] = item.type
            row["ledgerType"] = book?.ledgerType
            row["ledgerDisplayCurrency"] = book?.currency
            row["transactionCurrencyCode"] = item.currencyCode
            row["categoryBuyCurrency"] = cat?.buyCurrency
            row["categorySellCurrency"] = cat?.sellCurrency
            row["categoryBuyFeeRate"] = cat?.buyFeeRate?.text
            row["categorySellFeeRate"] = cat?.sellFeeRate?.text
            row["categoryTradeItemType"] = cat?.tradeItemType
            row["dateTs"] = item.date
            row["createdAtTs"] = item.createdAt
            row["updatedAtTs"] = item.updatedAt
            row["isDeleted"] = item.active ? "0" : "1"
            let fields = try keys.map { key -> String in
                guard let v = row[key] else { return "" }
                var s = "\(v)"
                if v is [Any] { s = String(decoding: try JSONSerialization.data(withJSONObject:v), as: UTF8.self) }
                if ["Note","Category","Ledger"].contains(key), let first = s.first, "=+-@\t\r".contains(first) { s = "'" + s }
                return s.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + s.replacingOccurrences(of:"\"",with:"\"\"") + "\"" : s
            }
            lines.append(fields.joined(separator:","))
        }
        return Data(lines.joined(separator:"\n").utf8)
    }
    static func fields(_ data: Data) throws -> [[String]] {
        guard var s = String(data:data, encoding:.utf8) else { throw LedgerError("请选择 UTF-8 编码的 CSV") }
        if s.first == "\u{feff}" { s.removeFirst() }
        let separator: Character = s.prefix { !$0.isNewline }.contains("\t") ? "\t" : ","
        var lines = [[String]](), row = [String](), field = "", quoted = false
        var iterator = s.makeIterator()
        var c = iterator.next()
        while let ch = c {
            c = iterator.next()
            if ch == "\"" {
                if quoted && c == "\"" { field.append(ch); c = iterator.next() }
                else { quoted.toggle() }
            } else if !quoted && (ch == separator || ch.isNewline) {
                row.append(field)
                field = ""
                if ch.isNewline { if row != [""] { lines.append(row) }; row = [] }
            } else { field.append(ch) }
        }
        if !row.isEmpty || !field.isEmpty { row.append(field); lines.append(row) }
        guard !quoted, let header = lines.first, Set(header).count == header.count, header.contains("Amount"), header.contains("Category") else { throw LedgerError("CSV 表头或引号有误") }
        return lines
    }
    static func importCSV(_ data: Data, into original: Snapshot, restore: Bool = false) throws -> Snapshot {
        var value = original
        let lines = try fields(data)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var ids = Set(value.transactions.map(\.id))
        for (i, fields) in lines.dropFirst().enumerated() {
            let error = LedgerError("无法导入 CSV 第 \(i+2) 条，请检查金额、日期、类型和列数")
            guard fields.count == lines[0].count else { throw LedgerError("CSV 列数与标题不一致") }
            let row = Dictionary(uniqueKeysWithValues: zip(lines[0],fields))
            func get(_ key: String) -> String? { row[key].flatMap { $0.isEmpty ? nil : $0 } }
            func array<T:Decodable>(_ key: String) throws -> [T]? {
                guard let s = get(key) else { return nil }
                return try JSONDecoder().decode([T].self, from: Data(s.utf8))
            }
            let id = get("id") ?? uid()
            guard ids.insert(id).inserted else { continue }
            let target = restore ? (get("ledgerId") ?? "") : value.currentLedgerId
            guard let book = value.ledgers.first(where: { $0.id == target }) else { throw LedgerError("请选择有效账本") }
            guard
                  let date = get("dateTs").flatMap(Stamp.init) ?? formatter.date(from:row["Time"] ?? "")?.ms,
                  let amount = get("Amount")?.number else { throw LedgerError("金额或日期格式有误") }
            guard
                  let label = get("Category") else { throw LedgerError("缺少分类") }
            let type = get("rawType") ?? (["收入","卖出"].contains(row["Type"]) ? "income" : "expense")
            guard ["income","expense"].contains(type), (get("ledgerType") == "trading") == book.trading else { throw error }
            let kind = book.trading ? "trade" : type
            let match = value.categories.first { $0.ledgerId == target && $0.type == kind && ($0.id == get("categoryId") || (!restore && $0.active && $0.name == label)) }
            var cat = match ?? Category(ledgerId: target, name: label, type: kind, tradeItemType: get("categoryTradeItemType"), buyFeeRate: get("categoryBuyFeeRate")?.number, sellFeeRate: get("categorySellFeeRate")?.number, buyCurrency: get("categoryBuyCurrency"), sellCurrency: get("categorySellCurrency"), order: value.categories.count)
            if match == nil {
                if restore { cat.id = get("categoryId") ?? cat.id }
                value.categories.put(cat)
            }
            var entry = Entry(id:id, ledgerId:target, amount:amount, type:type, categoryId:cat.id, date:date, note:row["Note"] ?? "")
            entry.createdAt = get("createdAtTs").flatMap(Stamp.init) ?? date
            entry.updatedAt = get("updatedAtTs").flatMap(Stamp.init) ?? entry.createdAt
            entry.isDeleted = get("isDeleted") == "1"
            entry.attachments = try array("attachments") ?? []
            entry.currencyCode = get("transactionCurrencyCode")
            entry.originalAmount = get("originalAmount")?.number
            entry.originalGrossAmount = get("originalGrossAmount")?.number
            entry.exchangeRateToCny = get("exchangeRateToCny")?.number
            entry.exchangeRateUpdatedAt = get("exchangeRateUpdatedAt").flatMap(Stamp.init)
            entry.exchangeRateSource = get("exchangeRateSource")
            entry.tradeAction = get("tradeAction")
            entry.tradeQuantity = get("tradeQuantity")?.number
            entry.tradeGrossAmount = get("tradeGrossAmount")?.number
            entry.tradeFeeAmount = get("tradeFeeAmount")?.number
            entry.tradeFeeRate = get("tradeFeeRate")?.number
            entry.tradeAllocations = try array("tradeAllocations")
            entry.tradeKeys = try array("tradeKeys")
            entry.tradeKeyAllocations = try array("tradeKeyAllocations")
            value.transactions.append(entry)
        }
        try validate(value)
        return value
    }
}
