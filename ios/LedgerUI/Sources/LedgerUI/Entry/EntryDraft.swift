import Foundation
import LedgerCore

/// The editor and the two layout controls must interpret the same saved values.
struct EntryLayout: Equatable, Sendable {
    static let heights = 20...60
    static let counts = 4...6
    let height: Int
    let columns: Int
    let highContrast: Bool

    init(_ settings: Fields) {
        let percent = Int(settings["keypadHeight"]?.millis ?? 40)
        let count = Int(settings["categoryRows"]?.millis ?? 5)
        height = min(Self.heights.upperBound, max(Self.heights.lowerBound, percent == 0 ? 40 : percent))
        columns = min(Self.counts.upperBound, max(Self.counts.lowerBound, count == 0 ? 5 : count))
        highContrast = settings["fontContrast"] == .string("high")
    }
}

struct EntryMessage: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

struct EntryPhoto: Identifiable {
    let id: String
    let original: Bool
    var bytes: Data?
    var failed = false

    init(key: String) {
        id = key
        original = true
    }
    init(data: Data) {
        id = UUID().uuidString.lowercased()
        original = false
        bytes = data
    }
}

struct EntryGroup: Identifiable {
    let id: String
    let title: String
    let members: [Fields]
}

struct EntryDraft {
    enum Field { case amount, quantity, feeRate }
    let original: Fields?
    let id: String
    let ledgerID: String
    let trading: Bool
    let settings: Fields
    let layout: EntryLayout
    let catalog: SearchCatalog
    let lots: [String: [LedgerMath.Lot]]
    let entries: [String: Fields]
    let stockFailed: Bool
    var type: LedgerEntryType
    var categoryID: String?
    var expanded = Set<String>()
    var amount: EntryAmount
    var date: Date
    var note: String
    var photos: [EntryPhoto]
    var confirmedRemovals = Set<String>()
    var field: Field = .amount
    var collapsed: Bool
    var choosing: Bool
    var quantity: String
    var fee: String
    var allocations: [String: Decimal] = [:]
    var batchMode = false
    var selectedSlot: Int?
    var keySlots: [Int: CardSlot] = [:]
    var previewRates: [String: EntryRate] = [:]

    init(
        input: HomeInput, current: String, type requested: LedgerEntryType,
        original: Fields? = nil, now: Date = .now, clipboardImage: Data? = nil, prefill: EntryPrefill? = nil
    ) {
        let ledger = original?["ledgerId"]?.string ?? current
        let catalog = SearchCatalog(input, ledgerID: ledger)
        self.catalog = catalog
        ledgerID = ledger
        trading = catalog.books[ledger]?["ledgerType"] == .string("trading")
        self.original = original
        id = original?["id"]?.string ?? UUID().uuidString.lowercased()
        settings = input.settings
        layout = EntryLayout(input.settings)
        type = original?["type"]?.string.flatMap(LedgerEntryType.init(rawValue:)) ?? requested
        categoryID = original?["categoryId"]?.string
        let seed = original == nil ? prefill : nil
        note = original?["note"]?.string ?? seed?.note ?? ""
        date = original?["date"]?.millis.map { Date(ms: $0) } ?? now
        photos = original?["attachments"]?.array?.compactMap { $0.string.map(EntryPhoto.init(key:)) } ?? []
        if let clipboardImage { photos.append(EntryPhoto(data: clipboardImage)) }
        let gross = original?["originalGrossAmount"]?.number ?? original?["tradeGrossAmount"]?.number
        let units = original?["tradeQuantity"]?.number ?? 0
        if let gross, units > 0 {
            amount = EntryAmount(LedgerMath.rounded(gross / units))
        } else {
            amount = EntryAmount(gross ?? original?["amount"]?.number ?? seed?.amount ?? 0)
        }
        quantity = Self.raw(original?["tradeQuantity"]?.number ?? 1)
        fee = Self.raw(original?["tradeFeeRate"]?.number ?? 0)
        let live = trading ? input.rows.filter { $0.isLive && $0["ledgerId"]?.string == ledger } : []
        entries = Dictionary(live.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        let inventory =
            trading ? try? LedgerMath.inventory(live, ledgerID: ledger, excluding: original?["id"]?.string) : nil
        lots = inventory?.lots ?? [:]
        stockFailed = trading && inventory == nil
        if let name = seed?.categoryName {
            let requestedKind = trading ? "trade" : requested.rawValue
            categoryID =
                catalog.categories.first {
                    $0["type"]?.string == requestedKind && $0["name"]?.string == name
                }?.recordID
        }
        collapsed = categoryID == nil
        choosing = trading && categoryID == nil
        if selected == nil {
            categoryID = nil
            collapsed = true
            choosing = trading
        }
        if trading {
            if original?["tradeFeeRate"]?.number == nil { fee = Self.raw(defaultFee) }
            if let snapshot = input.preferences["personal-ledger-exchange-rates:CNY"],
                let data = try? JSONDecoder().decode(Fields.self, from: Data(snapshot.utf8))
            {
                for code in (data["rates"]?.object ?? [:]).keys {
                    previewRates[code] = EntryRate.from(data, currency: code)
                }
            }
            restoreTrade()
        }
    }

    static func raw(_ value: Decimal) -> String { NSDecimalNumber(decimal: value).stringValue }
    static func formatted(_ value: Decimal) -> String {
        LedgerMoney.format(LedgerMath.rounded(value), code: nil)
    }
    var columns: Int { layout.columns }
    var heightPercent: CGFloat { CGFloat(layout.height) }
    var highContrast: Bool { layout.highContrast }
    var categories: [Fields] {
        catalog.categories.filter { $0["type"]?.string == (trading ? "trade" : type.rawValue) }
    }
    var selected: Fields? { categories.first { $0.recordID == categoryID } }
    var sections: (groups: [EntryGroup], others: [Fields]) {
        let visible = settings["categoryGroupVisibility"]?.object ?? [:]
        let available = categories
        var claimed = Set<String>()
        let groups = catalog.groups.compactMap { group -> EntryGroup? in
            guard visible[group.id] != .bool(false) else { return nil }
            let rows = available.filter { group.members.contains($0.recordID) }
            if rows.isEmpty { return nil }
            claimed.formUnion(group.members)
            return EntryGroup(id: group.id, title: group.name, members: rows)
        }
        return (groups, available.filter { !claimed.contains($0.recordID) })
    }
    var quickNotes: [String] {
        guard let categoryID else { return [] }
        return settings["categoryNotes"]?.object?[categoryID]?.array?.compactMap(\.string) ?? []
    }

    mutating func changeType(_ next: LedgerEntryType) {
        guard next != type else { return }
        type = next
        expanded.removeAll()
        if !trading || original == nil {
            collapsed = true
            categoryID = nil
        }
        field = .amount
        if trading {
            choosing = true
            if original == nil {
                allocations.removeAll()
                batchMode = false
                keySlots.removeAll()
                selectedSlot = nil
            }
            fee =
                original?["type"] == .string(type.rawValue)
                ? Self.raw(original?["tradeFeeRate"]?.number ?? defaultFee) : Self.raw(defaultFee)
        }
    }

    mutating func choose(_ category: Fields) {
        let changed = categoryID != category.recordID
        categoryID = category.recordID
        collapsed = false
        field = .amount
        choosing = false
        if trading {
            fee = Self.raw(defaultFee)
            if type == .income {
                allocations.removeAll()
                batchMode = false
            }
            if changed {
                selectedSlot = nil
                keySlots.removeAll()
            }
        }
    }

    mutating func press(_ key: String) {
        switch field {
        case .amount: amount.press(key)
        case .feeRate: fee = EntryAmount.numberKey(key, in: fee, integer: false)
        case .quantity:
            let next = EntryAmount.numberKey(key, in: quantity, integer: cardCategory)
            if next == quantity { return }
            quantity = next
            if cardCategory && type == .expense {
                let count = cardCount
                keySlots = keySlots.filter { $0.key < count }
                if let index = selectedSlot, index >= count { selectedSlot = nil }
            } else if cardCategory && batchMode {
                allocateFirst(Decimal(cardCount))
                quantity = Self.raw(allocated)
            }
        }
    }

    mutating func removePhoto(_ id: String) {
        guard let item = photos.first(where: { $0.id == id }) else { return }
        photos.removeAll { $0.id == id }
        if item.original { confirmedRemovals.insert(id) }
    }

    func saveRequest(rate: EntryRate?) throws -> EntrySave {
        let price = try amount.result()
        guard price > 0, let categoryID, selected != nil else { throw EntryAmount.Failure.invalid }
        var fields: Fields = [
            "ledgerId": .string(ledgerID), "amount": .number(price), "categoryId": .string(categoryID),
            "type": .string(type.rawValue), "date": .number(Decimal(date.ms)), "note": .string(note),
            "attachments": .array(photos.map { .string($0.id) }), "currencyCode": .string("CNY"),
        ]
        // Clear fields that cannot be carried between buy/sell or ordinary entries.
        for key in [
            "tradeAction", "tradeQuantity", "tradeGrossAmount", "tradeFeeRate", "tradeFeeAmount",
            "tradeAllocations", "tradeKeys", "tradeKeyAllocations", "originalAmount", "originalGrossAmount",
            "exchangeRateToCny", "exchangeRateUpdatedAt", "exchangeRateSource",
        ] {
            fields[key] = .null
        }
        if trading {
            try prepareTrade(price: price, rate: rate, fields: &fields)
        }
        var images: [String: Data] = [:]
        for item in photos where !item.original {
            guard let data = item.bytes else { throw EntryFailure.invalidAttachment }
            images[item.id] = data
        }
        return EntrySave(
            id: id, original: original, fields: fields, newImages: images,
            confirmedRemovals: confirmedRemovals)
    }
}
