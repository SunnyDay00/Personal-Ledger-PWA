import Foundation

struct Lot: Identifiable {
    let buy: Entry
    var remaining: Decimal
    var keys: [CardKey]
    var id: String { buy.id }
    var unitCost: Decimal {
        let quantity = buy.tradeQuantity ?? 1
        guard quantity > 0 else { return 0 }
        let gross = buy.tradeGrossAmount ?? buy.amount
        let unit = gross / quantity
        // Match services/ledgerUtils.ts: fees are rounded per unit before lot allocation.
        if let rate = buy.tradeFeeRate, rate > 0 { return unit + (unit * rate / 100).rounded() }
        let fee = buy.tradeFeeAmount ?? max(0,buy.amount - gross)
        return unit + (fee / quantity).rounded()
    }
}

struct Inventory {
    private(set) var lots: [Lot] = []
    private(set) var profits: [String:Decimal] = [:]
    private(set) var invalid = Set<String>()
    var available: [Lot] { lots.filter { $0.remaining > 0 } }
    var quantity: Decimal { lots.reduce(0) { $0 + $1.remaining } }

    init(_ entries: [Entry]) {
        let rows = entries.live.sorted { ($0.date, $0.createdAt, $0.id) < ($1.date, $1.createdAt, $1.id) }
        for row in rows {
            let quantity = row.tradeQuantity ?? 1
            guard quantity > 0 else { invalid.insert(row.id); continue }
            if !row.income {
                lots.append(Lot(buy: row, remaining: quantity, keys: row.tradeKeys ?? []))
                continue
            }
            let previous = lots
            do {
                let plan = try planSale(quantity, explicit: row.tradeAllocations, keys: row.tradeKeyAllocations)
                var cost: Decimal = 0
                for part in plan {
                    guard let i = lots.firstIndex(where: { $0.id == part.buyTransactionId }) else { throw Self.insufficient }
                    cost += lots[i].unitCost * part.quantity
                    lots[i].remaining -= part.quantity
                    if !lots[i].keys.isEmpty {
                        let selected = (row.tradeKeyAllocations ?? []).filter { $0.buyTransactionId == part.buyTransactionId }
                        let ids = Set(selected.map(\.keyId))
                        guard Decimal(ids.count) == part.quantity, ids.count == selected.count,
                              ids.isSubset(of: Set(lots[i].keys.map(\.id))) else { throw Self.insufficient }
                        lots[i].keys.removeAll { ids.contains($0.id) }
                    }
                }
                profits[row.id] = (row.amount - cost).rounded()
            } catch {
                lots = previous
                invalid.insert(row.id)
            }
        }
    }
    static var insufficient: LedgerError { LedgerError("卖出数量超过可用批次，或卡密已售出。请检查日期与数量。") }
    func planSale(_ quantity: Decimal, explicit: [Allocation]? = nil, keys: [KeySale]? = nil) throws -> [Allocation] {
        var rest = quantity
        var result: [Allocation] = []
        var remaining = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0.remaining) })
        if let keys, !keys.isEmpty {
            guard Set(keys.map(\.keyId)).count == keys.count else { throw Self.insufficient }
            for key in keys {
                guard available.contains(where: { $0.id == key.buyTransactionId && $0.keys.contains { $0.id == key.keyId && $0.value == key.value } }) else { throw Self.insufficient }
            }
            result = Dictionary(grouping: keys, by: \.buyTransactionId).map { Allocation(buyTransactionId: $0.key, quantity: Decimal($0.value.count)) }
        } else if let explicit, !explicit.isEmpty {
            result = explicit
        } else {
            var wanted = quantity
            for lot in available where wanted > 0 {
                let n = min(lot.remaining, wanted)
                result.append(Allocation(buyTransactionId: lot.id, quantity: n))
                wanted -= n
            }
        }
        for part in result {
            let balance = remaining[part.buyTransactionId] ?? 0
            guard part.quantity > 0, balance >= part.quantity else { throw Self.insufficient }
            remaining[part.buyTransactionId] = balance - part.quantity
            rest -= part.quantity
        }
        guard quantity > 0, rest == 0 else { throw Self.insufficient }
        return result
    }
}
extension Entry {
    mutating func price(unit: Decimal, quantity: Decimal, fee: Decimal, currency: String, rate: Decimal) throws {
        guard unit > 0, quantity > 0, fee >= 0, fee < 100, rate > 0 else { throw LedgerError("请检查单价、数量、汇率及手续费率") }
        let original = (unit * quantity).rounded()
        let gross = (original * rate).rounded()
        let charge = (gross * fee / 100).rounded()
        let localCharge = (original * fee / 100).rounded()
        amount = income ? gross - charge : gross + charge
        guard amount > 0, !amount.isNaN else { throw LedgerError("金额必须大于零") }
        tradeAction = income ? "sell" : "buy"
        tradeQuantity = quantity
        tradeGrossAmount = gross
        tradeFeeAmount = charge
        tradeFeeRate = fee
        currencyCode = currency
        originalGrossAmount = original
        originalAmount = income ? original - localCharge : original + localCharge
        exchangeRateToCny = rate
    }
}
extension Snapshot {
    func inventory(_ id: String, excluding: String? = nil, through: Stamp = .max) -> Inventory {
        Inventory(items.filter { $0.categoryId == id && $0.id != excluding && $0.date <= through })
    }
    func verifyTradeChanges(from old: Snapshot) throws {
        for category in labels where category.type == "trade" {
            let before = old.inventory(category.id)
            let after = inventory(category.id)
            guard after.invalid.isSubset(of: before.invalid) else { throw Inventory.insufficient }
        }
    }
    @discardableResult
    mutating func runRules(through now: Date, calendar cal: Calendar = Period.calendar) -> Int {
        guard var rules = settings.autoRecords else { return 0 }
        var known = Set(transactions.map(\.id))
        var count = 0
        for i in rules.indices {
            let rule = rules[i]
            guard rule.enabled, rule.amount > 0,
                  books.contains(where: { $0.id == rule.ledgerId && !$0.trading }),
                  categories.contains(where: { $0.active && $0.id == rule.categoryId && $0.ledgerId == rule.ledgerId && $0.type == rule.type }) else { continue }
            let anchor = max(rule.createdAt, rule.lastRunAt ?? 0)
            guard anchor > 0, anchor <= now.ms else { continue }
            let parts = rule.schedule.time.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { continue }
            var day = cal.startOfDay(for: Date(ms: anchor))
            var runs = 0
            while day <= now && runs < 366 {
                guard let scheduled = cal.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day),
                      let tomorrow = cal.date(byAdding: .day, value: 1, to: day) else { break }
                defer { day = tomorrow }
                guard scheduled.ms > anchor, scheduled <= now else { continue }
                switch rule.schedule.kind {
                case "monthly":
                    let last = cal.range(of: .day, in: .month, for: day)?.count ?? 28
                    guard cal.component(.day, from: day) == min(last, rule.schedule.dayOfMonth ?? 1) else { continue }
                case "weekly":
                    guard (rule.schedule.weekdays ?? [1]).contains(cal.component(.weekday, from: day) - 1) else { continue }
                case "daily": break
                default: continue
                }
                let parts = cal.dateComponents([.year,.month,.day], from: day)
                let suffix = String(format: "%04d%02d%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
                let id = "auto_\(rule.id)_\(suffix)"
                if known.insert(id).inserted {
                    transactions.append(Entry(id: id, ledgerId: rule.ledgerId, amount: rule.amount, type: rule.type,
                                              categoryId: rule.categoryId, date: scheduled.ms, note: rule.name, updatedAt: now.ms))
                    count += 1
                }
                runs += 1
                rules[i].lastRunAt = scheduled.ms
                rules[i].updatedAt = now.ms
            }
        }
        settings.autoRecords = rules
        return count
    }
}

// A small decimal expression evaluator for the native amount pad.
enum Calculator {
    static func value(_ expression: String) throws -> Decimal {
        let error = LedgerError("请补全金额算式，除数不能为零")
        var total: Decimal = 0, term: Decimal = 0, digits = ""
        var op: Character = "+"
        for char in expression + "+" {
            if char.isNumber || ".,，".contains(char) { digits.append(char); continue }
            guard let n = digits.number, "+-×÷*/".contains(char) else { throw error }
            switch op {
            case "+": total += term; term = n
            case "-": total += term; term = -n
            case "×", "*": term *= n
            default: guard n != 0 else { throw error }; term /= n
            }
            op = char
            digits = ""
        }
        let result = (total + term).rounded()
        guard !result.isNaN, result > 0, result < 100_000_000_000_000 else { throw error }
        return result
    }
}
