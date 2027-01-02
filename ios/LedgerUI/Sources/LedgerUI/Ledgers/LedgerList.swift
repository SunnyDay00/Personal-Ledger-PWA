import Foundation
import LedgerCore

struct LedgerDraft: Equatable {
    var expanded = false
    var name = ""
    var kind: LedgerKind = .accounting
    var currency = "CNY"

    var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canAdd: Bool { !trimmed.isEmpty && LedgerCurrencies.names[currency] != nil }
}

struct LedgerTotals: Equatable {
    var income = Decimal.zero
    var expense = Decimal.zero
    var incomeCount = 0
    var expenseCount = 0
    var balance: Decimal { income - expense }

    mutating func add(_ row: Fields) {
        let amount = row["amount"]?.number ?? 0
        if row["type"] == .string("income") {
            incomeCount += 1
            income += amount
        } else {
            expenseCount += 1
            expense += amount
        }
    }
}

/// The management tab shows lifetime totals for every ledger. A trade ledger's
/// balance is proceeds minus purchases, independent of the home profit figure.
struct LedgerCardData: Identifiable, Sendable {
    let ledger: Fields
    let totals: LedgerTotals
    let money: LedgerMoney
    let currency: String
    var id: String { ledger.recordID }
    var name: String { ledger["name"]?.string ?? "" }
    var initial: String { String(name.prefix(1)) }
    var trading: Bool { ledger["ledgerType"] == .string("trading") }
    var kindLabel: String { trading ? "买卖本" : "记账本" }
    var expenseLabel: String { trading ? "总买入" : "总支出" }
    var incomeLabel: String { trading ? "总卖出" : "总收入" }
    var balanceLabel: String {
        (totals.balance < 0 ? "-" : "") + money(abs(totals.balance))
    }

    var themeRGB: Int {
        let hex = ledger["themeColor"]?.string ?? ""
        guard hex.hasPrefix("#"), hex.count == 7, let rgb = Int(hex.dropFirst(), radix: 16) else {
            return 0x007AFF
        }
        return rgb
    }

    func creationDate(zone: TimeZone = .current) -> String {
        let day = SearchDay(Date(ms: ledger["createdAt"]?.millis ?? 0), zone: zone)
        return String(format: "%04d年%02d月%02d日", day.year, day.month, day.day)
    }

    static func list(_ input: HomeInput) -> [Self] {
        let books = input.books.filter(\.isLive)
        let ids = Set(books.map(\.recordID))
        var totals: [String: LedgerTotals] = [:]
        for row in input.rows where row.isLive {
            guard let id = row["ledgerId"]?.string, ids.contains(id) else { continue }
            totals[id, default: LedgerTotals()].add(row)
        }
        let rates = input.rates
        return books.map { book in
            let code =
                book["displayCurrency"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
            let currency = LedgerCurrencies.names[code] == nil ? "CNY" : code
            var display = book
            display["displayCurrency"] = .string(currency)
            return Self(
                ledger: book, totals: totals[book.recordID] ?? LedgerTotals(),
                money: LedgerMoney(book: display, rates: rates), currency: currency)
        }
    }
}
