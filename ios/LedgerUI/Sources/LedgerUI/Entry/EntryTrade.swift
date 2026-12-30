import Foundation
import LedgerCore

struct CardSlot: Identifiable, Equatable {
    let id: String
    var value: String
    init(id: String = UUID().uuidString.lowercased(), value: String) {
        self.id = id
        self.value = value
    }
    init?(_ item: LedgerValue) {
        guard let row = item.object, let value = row["value"]?.string else { return nil }
        self.init(id: row["id"]?.string ?? row["keyId"]?.string ?? row["key_id"]?.string ?? value, value: value)
    }
}

struct AllocatedCard: Identifiable {
    let lot: String
    let card: CardSlot
    var id: String { lot + ":" + card.id }
    var value: LedgerValue {
        .object(["buyTransactionId": .string(lot), "keyId": .string(card.id), "value": .string(card.value)])
    }
}

extension EntryDraft {
    var buying: Bool { type == .expense }
    var cardCategory: Bool { selected?["tradeItemType"] == .string("cardKey") }
    var defaultFee: Decimal { selected?[buying ? "buyFeeRate" : "sellFeeRate"]?.number ?? 0 }
    var feePercent: Decimal? { fee.isEmpty ? defaultFee : InputAmount.decimal(fee) }
    var cardCount: Int {
        guard let number = InputAmount.decimal(quantity), number > 0,
            number < Decimal(Int.max)
        else { return 0 }
        return NSDecimalNumber(decimal: number).intValue
    }

    var currency: String {
        guard trading else { return "CNY" }
        let raw = original == nil ? selected?[buying ? "buyCurrency" : "sellCurrency"] : original?["currencyCode"]
        let code = raw?.string?.uppercased() ?? "CNY"
        return LedgerCurrencies.names[code] == nil ? "CNY" : code
    }
    var bookedRate: EntryRate? {
        guard let value = original?["exchangeRateToCny"]?.number, value > 0 else { return nil }
        return EntryRate(
            cny: value, stamp: original?["exchangeRateUpdatedAt"] ?? .null,
            source: original?["exchangeRateSource"] ?? .null)
    }
    var rate: EntryRate? {
        bookedRate ?? previewRates[currency]
            ?? (currency == "CNY" ? EntryRate(cny: 1, source: .string("local")) : nil)
    }
    var available: [LedgerMath.Lot] {
        (lots[categoryID ?? ""] ?? []).filter { cardCategory ? !$0.keys.isEmpty : $0.remaining > 0 }
    }
    func stock(_ category: Fields) -> Decimal {
        let cards = category["tradeItemType"] == .string("cardKey")
        return (lots[category.recordID] ?? []).reduce(0) { $0 + (cards ? Decimal($1.keys.count) : $1.remaining) }
    }
    var inventory: Decimal { selected.map(stock) ?? 0 }
    var allocated: Decimal { allocations.values.reduce(Decimal.zero, +) }

    mutating func restoreTrade() {
        guard let original else { return }
        if buying {
            for (index, value) in (original["tradeKeys"]?.array ?? []).enumerated() {
                keySlots[index] = CardSlot(value)
            }
            return
        }
        if cardCategory {
            for link in original["tradeKeyAllocations"]?.array ?? [] {
                if let source = link.object?["buyTransactionId"]?.string
                    ?? link.object?["buy_transaction_id"]?.string
                {
                    allocations[source, default: 0] += 1
                }
            }
            batchMode = !allocations.isEmpty
        } else {
            for link in original["tradeAllocations"]?.array ?? [] {
                if let row = link.object,
                    let source = row["buyTransactionId"]?.string ?? row["buy_transaction_id"]?.string
                        ?? row["id"]?.string,
                    let count = row["quantity"]?.number
                {
                    allocations[source, default: 0] += count
                }
            }
            if allocations.isEmpty { allocateFirst(original["tradeQuantity"]?.number ?? 0) }
        }
    }

    mutating func pasteCards(_ text: String, from start: Int) throws {
        let values = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !values.isEmpty else { throw EntryMessage("剪贴板中没有可粘贴的卡密") }
        guard start >= 0 && start < cardCount else { return }
        for (offset, value) in values.prefix(cardCount - start).enumerated() {
            let index = start + offset
            if keySlots[index] == nil {
                keySlots[index] = CardSlot(value: value)
            } else {
                keySlots[index]?.value = value
            }
        }
        selectedSlot = min(start + values.count, cardCount - 1)
    }

    mutating func setBatch(_ enabled: Bool) {
        batchMode = enabled
        if enabled {
            allocateFirst(Decimal(cardCount))
            quantity = Self.raw(allocated)
        } else {
            allocations.removeAll()
        }
    }
    mutating func allocateFirst(_ requested: Decimal) {
        allocations = [:]
        var remaining = requested
        for lot in available where remaining > 0 {
            let take = min(remaining, cardCategory ? Decimal(lot.keys.count) : lot.remaining)
            allocations[lot.id] = take
            remaining -= take
        }
    }
    mutating func setAllocation(_ lot: LedgerMath.Lot, _ number: Decimal) {
        let limit = cardCategory ? Decimal(lot.keys.count) : lot.remaining
        let value = max(0, min(number, limit))
        let count = cardCategory ? Decimal(NSDecimalNumber(decimal: value).intValue) : LedgerMath.rounded(value)
        allocations[lot.id] = count == 0 ? nil : count
        if cardCategory { quantity = Self.raw(allocated) }
    }

    var selectedCards: [AllocatedCard] {
        guard !buying, cardCategory, cardCount > 0 else { return [] }
        var result: [AllocatedCard] = []
        var left = cardCount
        for lot in available {
            let count = batchMode ? NSDecimalNumber(decimal: allocations[lot.id] ?? 0).intValue : left
            guard count > 0 else { continue }
            let list = entries[lot.id]?["tradeKeys"]?.array?.compactMap(CardSlot.init) ?? []
            let cards = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Keep the exact cards from an existing sale at the front of their batch.
            let prior = batchMode ? original?["tradeKeyAllocations"]?.array ?? [] : []
            let retained = prior.compactMap { item -> String? in
                guard let row = item.object,
                    (row["buyTransactionId"] ?? row["buy_transaction_id"]) == .string(lot.id)
                else { return nil }
                return row["keyId"]?.string ?? row["key_id"]?.string
            }
            let preferred = Set(retained)
            let availableIDs = Set(lot.keys)
            let keys = retained.filter { availableIDs.contains($0) } + lot.keys.filter { !preferred.contains($0) }
            for key in keys.prefix(count) {
                if let card = cards[key] { result.append(AllocatedCard(lot: lot.id, card: card)) }
            }
            left -= min(count, lot.keys.count)
            if !batchMode && left == 0 { break }
        }
        return result
    }

    var selectedLots: [(lot: LedgerMath.Lot, count: Decimal)] {
        guard !buying else { return [] }
        var counts = allocations
        if cardCategory {
            counts = [:]
            for item in selectedCards { counts[item.lot, default: 0] += 1 }
        }
        return available.compactMap { lot in
            guard let count = counts[lot.id], count > 0 else { return nil }
            return (lot, count)
        }
    }
    var units: Decimal {
        buying ? (InputAmount.decimal(quantity) ?? 0) : selectedLots.reduce(0) { $0 + $1.count }
    }
    var sellCost: Decimal? {
        let parts = selectedLots
        guard !parts.isEmpty, parts.allSatisfy({ $0.count <= $0.lot.remaining }) else { return nil }
        return LedgerMath.rounded(parts.reduce(Decimal.zero) { $0 + $1.count * $1.lot.unitCost })
    }
    var subtotal: Decimal? {
        guard let value = try? amount.result(), units > 0 else { return nil }
        return LedgerMath.rounded(value * units)
    }
    var preview: LedgerMath.Quote? {
        guard let price = try? amount.result(), let rate, units > 0 else { return nil }
        return LedgerMath.previewQuote(
            price: price, quantity: units, cnyRate: rate.cny,
            feePercent: feePercent ?? 0, buying: buying)
    }

    func prepareTrade(price: Decimal, rate: EntryRate?, fields: inout Fields) throws {
        guard !stockFailed else { throw LedgerFailure.incompleteInventory }
        let quantity = units
        guard quantity > 0 else { throw EntryMessage(buying ? "请输入有效数量" : "请选择要卖出的买入批次和数量") }
        if cardCategory && buying {
            guard quantity == Decimal(cardCount) else { throw EntryMessage("卡密数量必须是整数") }
            guard keySlots.count == cardCount else { throw EntryFailure.missingKeys }
            var values = Set<String>()
            var cards: [LedgerValue] = []
            for index in 0..<cardCount {
                guard let key = keySlots[index] else { throw EntryFailure.missingKeys }
                let value = key.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty else { throw EntryFailure.missingKeys }
                if !values.insert(value).inserted { throw EntryMessage("同一买入记录中不能重复录入卡密") }
                cards.append(.object(["id": .string(key.id), "value": .string(value)]))
            }
            fields["tradeKeys"] = .array(cards)
        }
        if !buying {
            if cardCategory {
                let cards = selectedCards
                guard cards.count == cardCount else {
                    throw EntryMessage(
                        batchMode
                            ? "所选批次数量需等于卖出数量，当前已选 \(cards.count)"
                            : "卡密库存不足，当前可卖数量为 \(Self.raw(inventory))")
                }
                fields["tradeKeyAllocations"] = .array(cards.map(\.value))
            } else if allocated != quantity {
                throw EntryFailure.invalidQuantity
            }
            guard sellCost != nil, quantity <= inventory else { throw LedgerFailure.incompleteInventory }
            fields["tradeAllocations"] = .array(
                selectedLots.map {
                    .object(["buyTransactionId": .string($0.lot.id), "quantity": .number($0.count)])
                })
        }
        guard let rate else { throw EntryMessage("无法获取 \(currency) 的实时汇率，请联网刷新后重试") }
        guard let feePercent, feePercent >= 0 else { throw EntryMessage("请输入有效手续费率") }
        let quote = try LedgerMath.quote(
            price: price, quantity: quantity, cnyRate: rate.cny,
            feePercent: feePercent, buying: buying)
        fields["amount"] = .number(quote.amount)
        fields["tradeAction"] = .string(buying ? "buy" : "sell")
        fields["tradeQuantity"] = .number(quantity)
        fields["tradeGrossAmount"] = .number(quote.gross)
        fields["tradeFeeRate"] = .number(feePercent)
        fields["tradeFeeAmount"] = .number(quote.fee)
        fields["currencyCode"] = .string(currency)
        fields["originalAmount"] = .number(quote.originalAmount)
        fields["originalGrossAmount"] = .number(quote.originalGross)
        fields["exchangeRateToCny"] = .number(rate.cny)
        fields["exchangeRateUpdatedAt"] = rate.stamp
        fields["exchangeRateSource"] = rate.source
    }
}
