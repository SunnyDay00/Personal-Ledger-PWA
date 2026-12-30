import Foundation

public struct LedgerDisplayMoney: Sendable {
    public let code: String
    public let rate: Decimal
    public init(book: Fields, rates: Fields) {
        let display = (book["displayCurrency"]?.string ?? "CNY").uppercased()
        if display != "CNY", let value = rates[display]?.number, value > 0 {
            code = display
            rate = value
        } else {
            code = "CNY"
            rate = 1
        }
    }

    public static func format(_ amount: Decimal, code: String?) -> String {
        let places = amount == Decimal(NSDecimalNumber(decimal: amount).int64Value) ? 0 : 2
        let locale = Locale(identifier: "zh_CN")
        if let code {
            return amount.formatted(.currency(code: code).locale(locale).precision(.fractionLength(places)))
        }
        return amount.formatted(.number.locale(locale).precision(.fractionLength(places)))
    }

    public func callAsFunction(_ amount: Decimal, symbol: Bool = true) -> String {
        Self.format(amount * rate, code: symbol ? code : nil)
    }
}
