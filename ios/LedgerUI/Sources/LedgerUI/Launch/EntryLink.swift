import Foundation
import LedgerCore

/// Draft inputs never carry a transaction ID, revision or permission to save.
struct EntryPrefill: Sendable {
    let ledgerName: String?
    let categoryName: String?
    let amount: Decimal?
    let note: String
}

extension ShortcutRequest {
    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
            parts.scheme?.lowercased() == "personalledger", parts.host?.lowercased() == "add",
            parts.user == nil, parts.password == nil, parts.port == nil,
            parts.path.isEmpty || parts.path == "/"
        else { return nil }

        // URLSearchParams treats a literal + as space. Preserve %2B and take
        // the first occurrence of each key, including empty values.
        var query: [String: String] = [:]
        for item in (parts.percentEncodedQuery ?? "").split(separator: "&") {
            let pair = item.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = pair[0].replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            guard let name, query[name] == nil else { continue }
            let encoded = pair.count == 2 ? String(pair[1]) : ""
            query[name] = encoded.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        func value(_ key: String) -> String? {
            guard let text = query[key], !text.isEmpty else { return nil }
            return text
        }
        // Legacy shortcuts may contain a second layer of escaping for these three fields.
        func label(_ key: String) -> String? {
            guard let text = value(key) else { return nil }
            return text.removingPercentEncoding ?? text
        }
        type = value("type") == "income" ? .income : .expense
        ledgerID = value("ledgerId") ?? value("ledger_id")
        clipboard = nil
        prefill = EntryPrefill(
            ledgerName: label("ledger"), categoryName: label("category"),
            amount: Self.positiveAmount(value("amount")), note: label("note") ?? "")
    }

    private static func positiveAmount(_ source: String?) -> Decimal? {
        guard let value = source?.trimmingCharacters(in: .whitespacesAndNewlines),
            let range = value.range(
                of: #"^[+]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?"#, options: .regularExpression)
        else { return nil }
        let text = String(value[range])
        guard let amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")),
            !amount.isNaN, amount > 0
        else { return nil }
        return amount
    }
}
