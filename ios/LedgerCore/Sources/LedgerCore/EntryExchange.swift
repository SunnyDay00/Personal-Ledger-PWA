import Foundation

public struct EntryRate: Sendable, Equatable {
    public static let attribution = URL(string: "https://www.exchangerate-api.com")
    public let cny: Decimal
    public let stamp: LedgerValue
    public let source: LedgerValue

    public init(cny: Decimal, stamp: LedgerValue = .null, source: LedgerValue = .null) {
        self.cny = cny
        self.stamp = stamp
        self.source = source
    }

    public static func from(_ snapshot: Fields, currency: String) -> EntryRate? {
        let value = currency == "CNY" ? 1 : (snapshot["rates"]?.object?[currency]?.number ?? 0)
        guard value > 0 else { return nil }
        let date = snapshot["timeLastUpdateUnix"]?.number.map { LedgerValue.number($0 * 1000) }
        return EntryRate(
            cny: 1 / value, stamp: date ?? snapshot["fetchedAt"] ?? .null,
            source: snapshot["provider"] ?? .null)
    }

    static func fresh(_ snapshot: Fields, now: Decimal) -> Bool {
        if let next = snapshot["timeNextUpdateUnix"]?.number, next > 0 { return now < next * 1000 }
        return now < (snapshot["fetchedAt"]?.number ?? 0) + 86_400_000
    }
}

extension LedgerDatabase {
    /// Non-CNY transactions only. Existing booked rates are handled by the
    /// editor before reaching this lookup and are not refreshed on save.
    public func entryRate(currency: String, force: Bool = false) async throws -> EntryRate {
        let dataset = try activeID()
        let key = "personal-ledger-exchange-rates:CNY"
        let now = Decimal(Int64(Date.now.timeIntervalSince1970 * 1000))
        if !force, let raw = try storage.records(dataset, .preferences, id: key).first?.value["raw"]?.string,
            let snapshot = try? JSONDecoder().decode(Fields.self, from: Data(raw.utf8)),
            EntryRate.fresh(snapshot, now: now), let rate = EntryRate.from(snapshot, currency: currency)
        {
            return rate
        }
        guard let url = URL(string: "https://sync.sssr.edu.kg/exchange-rates/latest?base=CNY") else {
            throw LedgerFailure.unavailable
        }
        let client = URLSession(configuration: .ephemeral)
        defer { client.finishTasksAndInvalidate() }
        let (data, response) = try await client.data(from: url)
        try Task.checkCancellation()
        guard try activeID() == dataset, let http = response as? HTTPURLResponse,
            (200..<300).contains(http.statusCode),
            var snapshot = try? JSONDecoder().decode(Fields.self, from: data),
            snapshot["stale"]?.flag != true, let rates = snapshot["rates"]?.object
        else {
            throw LedgerFailure.unavailable
        }
        var valid: Fields = ["CNY": .number(1)]
        for (code, item) in rates where code.count == 3 {
            if let rate = item.number ?? item.string.flatMap({ Decimal(string: $0) }), rate > 0 {
                valid[code.uppercased()] = .number(rate)
            }
        }
        snapshot["rates"] = .object(valid)
        snapshot["provider"] = snapshot["provider"] ?? .string("ExchangeRate-API")
        snapshot["timeLastUpdateUnix"] = snapshot["timeLastUpdateUnix"] ?? snapshot["time_last_update_unix"]
        snapshot["timeNextUpdateUnix"] = snapshot["timeNextUpdateUnix"] ?? snapshot["time_next_update_unix"]
        snapshot["fetchedAt"] = .number(now)
        guard let rate = EntryRate.from(snapshot, currency: currency) else { throw LedgerFailure.unavailable }
        let raw = String(decoding: try canonical(snapshot), as: UTF8.self)
        try storage.save(dataset, .preferences, SourceRecord(id: key, value: ["raw": .string(raw)]))
        return rate
    }
}
