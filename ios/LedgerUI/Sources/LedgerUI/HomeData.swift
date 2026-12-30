import Foundation
import LedgerCore

typealias Period = LedgerMath.Period
public enum LedgerEntryType: String, Sendable { case income, expense }

extension Dictionary where Key == String, Value == LedgerValue {
    var recordID: String { self["id"]?.string ?? "" }
    var isLive: Bool { self["isDeleted"]?.flag != true }
}

extension Date {
    init(ms: Int64) { self.init(timeIntervalSince1970: Double(ms) / 1000) }
    var ms: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}

struct HomeInput: Sendable {
    let generation = UUID()
    var books: [Fields]
    var categories: [Fields]
    var rows: [Fields]
    var groups: [Fields] = []
    var history: [String] = []
    var settings: Fields = [:]
    var preferences: [String: String] = [:]
    var loggedIn = false
    var queued = 0
    var lastFailure: String?

    var selectedBook: Fields? {
        books.first { $0.recordID == preferences["lastLedgerId"] } ?? books.first
    }

    var rates: Fields {
        guard let json = preferences["personal-ledger-exchange-rates:CNY"],
            let snapshot = try? JSONDecoder().decode(Fields.self, from: Data(json.utf8))
        else { return [:] }
        return snapshot["rates"]?.object ?? [:]
    }
}

extension LedgerDatabase {
    /// Single actor turn. Do not retain account tokens or AI credentials in view state.
    func homeInput() throws -> HomeInput {
        let settings = try localSettings()
        let allowed: Set<String> = [
            "customThemeColor", "themeMode", "enableAnimations", "enableHaptics", "hapticStrength",
            "enableSound", "budget", "isFirstRun", "categoryNotes", "categoryGroupVisibility",
            "keypadHeight", "categoryRows", "fontContrast",
        ]
        var device: [String: String] = [:]
        for row in try rows(.preferences) {
            if let key = row["key"]?.string,
                ["lastLedgerId", "personal-ledger-stats-mode", "personal-ledger-exchange-rates:CNY"].contains(key)
            {
                device[key] = row["value"]?.string
            }
        }
        let loggedIn =
            settings["authMode"] == .string("authenticated")
            && !(settings["authSession"]?.object?["token"]?.string ?? "").isEmpty
        let log = try rows(.backupLogs).max { ($0["timestamp"]?.millis ?? 0) < ($1["timestamp"]?.millis ?? 0) }
        let failed = log?["status"] == .string("failure")
        return try HomeInput(
            books: rows(.ledgers).filter(\.isLive),
            categories: rows(.categories).filter(\.isLive).sorted {
                ($0["order"]?.number ?? 0) < ($1["order"]?.number ?? 0)
            },
            rows: rows(.transactions).filter(\.isLive).sorted {
                let a = $0["date"]?.millis ?? 0
                let b = $1["date"]?.millis ?? 0
                return a == b ? $0.recordID > $1.recordID : a > b
            },
            groups: rows(.categoryGroups).filter(\.isLive).sorted {
                ($0["order"]?.number ?? 0) < ($1["order"]?.number ?? 0)
            },
            history: settings["searchHistory"]?.array?.compactMap(\.string) ?? [],
            settings: settings.filter { allowed.contains($0.key) }, preferences: device, loggedIn: loggedIn,
            queued: rows(.syncQueue).count,
            lastFailure: failed ? (log?["message"]?.string ?? "请查看同步日志") : nil)
    }
}

struct LedgerMoney: Sendable {
    let code: String
    let rate: Decimal
    init(book: Fields, rates: Fields) {
        let display = (book["displayCurrency"]?.string ?? "CNY").uppercased()
        if display != "CNY", let value = rates[display]?.number, value > 0 {
            code = display
            rate = value
        } else {
            code = "CNY"
            rate = 1
        }
    }

    static func format(_ amount: Decimal, code: String?) -> String {
        let places = amount == Decimal(NSDecimalNumber(decimal: amount).int64Value) ? 0 : 2
        let locale = Locale(identifier: "zh_CN")
        if let code {
            return amount.formatted(.currency(code: code).locale(locale).precision(.fractionLength(places)))
        }
        return amount.formatted(.number.locale(locale).precision(.fractionLength(places)))
    }

    func callAsFunction(_ amount: Decimal, symbol: Bool = true) -> String {
        Self.format(amount * rate, code: symbol ? code : nil)
    }
}

struct TradeDetail: Sendable {
    var unitCost: Decimal?
    var sold: Decimal = 0
    var profit: Decimal?
    private var proceeds: Decimal = 0

    /// The original buy row counts explicit allocations over the full lifetime of a lot.
    /// Period profit and sell rows also account for historical sales without allocations.
    static func details(_ rows: [Fields], stock: LedgerMath.Inventory) -> [String: Self] {
        var result = stock.saleProfits.mapValues { TradeDetail(profit: $0) }
        var owners: [String: String] = [:]
        for (category, lots) in stock.lots {
            for lot in lots {
                owners[lot.id] = category
                let cost = lot.unitCost > 0 ? LedgerMath.rounded(lot.unitCost) : nil
                result[lot.id] = TradeDetail(unitCost: cost, profit: 0)
            }
        }
        for t in rows {
            let sale = t["tradeAction"]?.string.map { $0 == "sell" } ?? (t["type"] == .string("income"))
            guard sale, let quantity = t["tradeQuantity"]?.number, quantity > 0,
                let amount = t["amount"]?.number
            else { continue }
            for link in t["tradeAllocations"]?.array ?? [] {
                guard let a = link.object,
                    let id = a["buyTransactionId"]?.string ?? a["buy_transaction_id"]?.string ?? a["id"]?.string,
                    owners[id] == t["categoryId"]?.string, let used = a["quantity"]?.number, used > 0,
                    var detail = result[id], let cost = detail.unitCost
                else { continue }
                detail.sold = LedgerMath.rounded(detail.sold + used)
                detail.proceeds += (amount / quantity) * used
                detail.profit = LedgerMath.rounded(detail.proceeds) - LedgerMath.rounded(detail.sold * cost)
                result[id] = detail
            }
        }
        return result
    }
}

struct HomeBook: Sendable {
    let id: String
    let name: String
    let trading: Bool
    let theme: String
    let categories: [Fields]
    let byID: [String: Fields]
    let groups: [Fields]
    let rows: [Fields]
    let money: LedgerMoney
    var budget: Fields?
    let details: [String: TradeDetail]
    let realized: [String: Decimal]

    init(_ book: Fields, in input: HomeInput) throws {
        let key = book.recordID
        let trade = book["ledgerType"] == .string("trading")
        id = key
        name = book["name"]?.string ?? ""
        trading = trade
        let custom = input.settings["customThemeColor"]?.string ?? ""
        theme = custom.isEmpty ? (book["themeColor"]?.string ?? "#007AFF") : custom
        groups = input.groups.filter { $0.isLive && $0["ledgerId"]?.string == key }
        let list = input.categories.filter { $0.isLive && $0["ledgerId"]?.string == key }
        categories = list.filter { ($0["type"] == .string("trade")) == trade }
        byID = Dictionary(list.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        money = LedgerMoney(book: book, rates: input.rates)
        let config = input.settings["budget"]?.object
        budget = !trade && config?["enabled"]?.flag == true ? config : nil
        let entries = input.rows.filter { $0.isLive && $0["ledgerId"]?.string == key }
        rows = entries
        if trade {
            let stock = try LedgerMath.inventory(entries, ledgerID: key)
            details = TradeDetail.details(entries, stock: stock)
            realized = stock.realizedBySale
        } else {
            details = [:]
            realized = [:]
        }
    }

    var preferredPeriod: Period? {
        guard let budget else { return nil }
        return Period(rawValue: budget["displayType"]?.string ?? "") ?? .month
    }

    var incomeLabel: String { trading ? "卖出" : "收入" }
    var expenseLabel: String { trading ? "买入" : "支出" }
}
