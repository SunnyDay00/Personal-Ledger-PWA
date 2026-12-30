import Foundation

public enum LedgerMath {
    public static func rounded(_ value: Decimal) -> Decimal {
        var original = value
        var result = Decimal.zero
        NSDecimalRound(&result, &original, 2, .plain)
        return result
    }

    public struct Quote: Equatable, Sendable {
        public let originalGross, gross, fee, amount, originalAmount: Decimal
    }

    public static func quote(
        price: Decimal, quantity: Decimal, cnyRate: Decimal,
        feePercent: Decimal, buying: Bool
    ) throws -> Quote {
        guard price > 0, quantity > 0, cnyRate > 0, feePercent >= 0 else {
            throw LedgerFailure.invalidRecord
        }
        return previewQuote(
            price: price, quantity: quantity, cnyRate: cnyRate, feePercent: feePercent, buying: buying)
    }

    /// The draft can be zero while the keypad is open. Only quote() validates a save.
    public static func previewQuote(
        price: Decimal, quantity: Decimal, cnyRate: Decimal, feePercent: Decimal, buying: Bool
    ) -> Quote {
        let original = rounded(price * quantity)
        let gross = rounded(original * cnyRate)
        let fee = rounded(gross * feePercent / 100)
        let originalFee = rounded(original * feePercent / 100)
        func net(_ gross: Decimal, _ fee: Decimal) -> Decimal {
            max(0, rounded(buying ? gross + fee : gross - fee))
        }
        return Quote(
            originalGross: original, gross: gross, fee: fee, amount: net(gross, fee),
            originalAmount: net(original, originalFee))
    }

    public struct Lot: Sendable {
        public let id: String
        public fileprivate(set) var remaining: Decimal
        public let unitCost: Decimal
        public fileprivate(set) var keys: [String]
    }

    public struct Inventory: Sendable {
        public fileprivate(set) var lots: [String: [Lot]] = [:]
        public fileprivate(set) var cost: Decimal = 0
        public fileprivate(set) var profit: Decimal = 0
        /// The legacy summary counts even partially matched sales.
        public fileprivate(set) var realizedBySale: [String: Decimal] = [:]
        /// A sale with insufficient stock shows “-” in the original transaction list.
        public fileprivate(set) var saleProfits: [String: Decimal] = [:]
        public fileprivate(set) var missing: Set<String> = []
    }

    /// Build lots from all earlier purchases. Only realized results are
    /// restricted to the period. Amount on a sale already excludes its fee.
    public static func inventory(
        _ rows: [Fields], ledgerID: String, from: Int64 = .min,
        through: Int64 = .max, excluding: String? = nil
    ) throws -> Inventory {
        let entries = rows.filter {
            !$0.deleted && $0["ledgerId"]?.string == ledgerID && ($0["date"]?.millis ?? 0) <= through
                && (excluding == nil || $0["id"]?.string != excluding)
        }.sorted {
            let a = $0["date"]?.millis ?? 0
            let b = $1["date"]?.millis ?? 0
            if a != b { return a < b }
            return ($0["createdAt"]?.millis ?? 0) < ($1["createdAt"]?.millis ?? 0)
        }
        var result = Inventory()
        for item in entries {
            guard let quantity = item["tradeQuantity"]?.number, quantity > 0 else { continue }
            let id = try item.required("id")
            let category = try item.required("categoryId")
            guard let amount = item["amount"]?.number else { throw LedgerFailure.invalidRecord }
            let buying = item["tradeAction"]?.string.map { $0 == "buy" } ?? (item["type"] == .string("expense"))
            if buying {
                let originalGross = item["tradeGrossAmount"]?.number ?? 0
                let gross = originalGross > 0 ? originalGross : amount
                let price = gross / quantity
                let rate = item["tradeFeeRate"]?.number ?? 0
                let explicit = item["tradeFeeAmount"]?.number ?? 0
                let fee = explicit > 0 ? explicit : max(0, amount - gross)
                let unitFee = rounded(rate > 0 ? price * rate / 100 : fee / quantity)
                let keys = try (item["tradeKeys"]?.array ?? []).map { key -> String in
                    guard let obj = key.object,
                        let value = obj["id"]?.string ?? obj["keyId"]?.string ?? obj["key_id"]?.string
                            ?? obj["value"]?.string
                    else { throw LedgerFailure.invalidRecord }
                    return value
                }
                if !keys.isEmpty && (Decimal(keys.count) != quantity || Set(keys).count != keys.count) {
                    result.missing.insert(id)
                }
                result.lots[category, default: []].append(
                    Lot(id: id, remaining: quantity, unitCost: price + unitFee, keys: keys))
                continue
            }
            var lots = result.lots.removeValue(forKey: category) ?? []
            var cost = Decimal.zero
            var matched = Decimal.zero
            let cards = item["tradeKeyAllocations"]?.array ?? []
            let allocations = item["tradeAllocations"]?.array ?? []
            func take(_ buyID: String?, _ count: Decimal) {
                var needed = count
                for i in lots.indices
                where needed > 0 && lots[i].remaining > 0 && (buyID == nil || lots[i].id == buyID) {
                    let used = min(needed, lots[i].remaining)
                    cost += used * lots[i].unitCost
                    matched = rounded(matched + used)
                    lots[i].remaining = rounded(lots[i].remaining - used)
                    needed = rounded(needed - used)
                    if cards.isEmpty && !lots[i].keys.isEmpty {
                        let n = NSDecimalNumber(decimal: used).intValue
                        if Decimal(n) != used || n < 0 || n > lots[i].keys.count {
                            result.missing.insert(id)
                        } else {
                            lots[i].keys.removeFirst(n)
                        }
                    }
                }
            }
            if allocations.isEmpty {
                take(nil, quantity)
            } else {
                for allocation in allocations {
                    guard let row = allocation.object,
                        let buyID = row["buyTransactionId"]?.string ?? row["buy_transaction_id"]?.string
                            ?? row["id"]?.string,
                        let count = row["quantity"]?.number, count > 0
                    else { throw LedgerFailure.invalidRecord }
                    take(buyID, rounded(count))
                }
            }
            if matched != quantity { result.missing.insert(id) }
            if !cards.isEmpty {
                if Decimal(cards.count) != quantity { result.missing.insert(id) }
                for card in cards {
                    guard let data = card.object,
                        let buy = data["buyTransactionId"]?.string ?? data["buy_transaction_id"]?.string,
                        let key = data["keyId"]?.string ?? data["key_id"]?.string ?? data["id"]?.string,
                        let i = lots.firstIndex(where: { $0.id == buy }),
                        let j = lots[i].keys.firstIndex(of: key)
                    else {
                        result.missing.insert(id)
                        continue
                    }
                    lots[i].keys.remove(at: j)
                }
            }
            result.lots[category] = lots
            result.realizedBySale[id] = amount - rounded(cost)
            if matched >= quantity {
                result.saleProfits[id] = rounded(amount - rounded(cost))
            }
            if (item["date"]?.millis ?? 0) >= from {
                result.cost += rounded(cost)
                result.profit += amount - rounded(cost)
            }
        }
        result.cost = rounded(result.cost)
        result.profit = rounded(result.profit)
        return result
    }

    public enum Period: String, Sendable { case week, month, year }

    public static func bounds(_ period: Period, date: Date, zone: TimeZone = .current) throws -> Range<Int64> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        calendar.firstWeekday = 2
        let unit: Calendar.Component = period == .week ? .weekOfYear : (period == .month ? .month : .year)
        guard let interval = calendar.dateInterval(of: unit, for: date) else { throw LedgerFailure.invalidRecord }
        return Int64(
            (interval.start.timeIntervalSince1970 * 1000).rounded())..<Int64(
                (interval.end.timeIntervalSince1970 * 1000).rounded())
    }

    public struct Summary: Sendable {
        public var income: Decimal = 0
        public var expense: Decimal = 0
        public var balance: Decimal { income - expense }
        public var counts: [String: Int] = [:]
        public var amounts: [String: Decimal] = [:]
        public enum BudgetState: Sendable { case normal, warning, over }
        public func budget(limit: Decimal, threshold: Decimal) -> BudgetState {
            if expense > limit { return .over }
            return limit > 0 && expense * 100 > threshold * limit ? .warning : .normal
        }
    }

    public static func summary(_ rows: [Fields], ledgerID: String, period: Range<Int64>) throws -> Summary {
        var result = Summary()
        for row in rows where !row.deleted && row["ledgerId"] == .string(ledgerID) {
            guard let date = row["date"]?.millis, let value = row["amount"]?.number else {
                throw LedgerFailure.invalidRecord
            }
            guard period.contains(date) else { continue }
            if row["type"] == .string("income") { result.income += value } else { result.expense += value }
            let category = row["categoryId"]?.string ?? ""
            result.amounts[category, default: 0] += value
            result.counts[category, default: 0] += 1
        }
        return result
    }
}
