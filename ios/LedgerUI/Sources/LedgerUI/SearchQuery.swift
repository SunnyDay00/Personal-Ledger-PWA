import Foundation
import LedgerCore

/// The old date control passes an ISO date without a zone to JavaScript.
/// Its filtering bounds use midnight UTC. The result row uses local time.
struct SearchDay: Hashable, Sendable {
    let year: Int
    let month: Int
    let day: Int

    init(_ date: Date, zone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        year = calendar.component(.year, from: date)
        month = calendar.component(.month, from: date)
        day = calendar.component(.day, from: date)
    }

    func date(in zone: TimeZone = .current) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
    }
    var start: Int64 { date(in: .gmt).ms }
    var text: String { String(format: "%04d-%02d-%02d", year, month, day) }
}

struct SearchFilters: Equatable, Sendable {
    enum Comparison: String, Sendable { case none, gt, lt }
    enum Image: String, Sendable { case all, hasImage, noImage }
    var start: SearchDay?
    var end: SearchDay?
    var type: LedgerEntryType?
    var category: String?
    var group: String?
    var comparison: Comparison = .none
    var amount = ""
    var image: Image = .all
    private(set) var allBooks = false

    mutating func scope(_ all: Bool) {
        allBooks = all
        if all {
            category = nil
            group = nil
        }
    }

    // Preserve the original chip count. Amount and scope activate filtering
    // without contributing to the numeric badge.
    var badge: Int {
        [start != nil || end != nil, type != nil, category != nil, group != nil, image != .all]
            .filter { $0 }.count
    }
    var hasAmount: Bool { comparison != .none && !amount.isEmpty }
    var active: Bool { badge > 0 || allBooks || hasAmount }
    var dateLabel: String? {
        if let start, let end { return "\(start.text) ~ \(end.text)" }
        if let start { return start.text + " 起" }
        if let end { return "至 " + end.text }
        return nil
    }
}

struct SearchCatalog: Sendable {
    struct Group: Identifiable, Sendable {
        let id: String
        let name: String
        let members: Set<String>
    }
    let ledgerID: String
    let categories: [Fields]
    let groups: [Group]
    let categoryByID: [String: Fields]
    let books: [String: Fields]
    let rates: Fields
    private let entries: [Fields]

    init(_ input: HomeInput, ledgerID: String) {
        self.ledgerID = ledgerID
        rates = input.rates
        books = Dictionary(
            input.books.filter(\.isLive).map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        let available = input.categories.filter(\.isLive)
        categoryByID = Dictionary(available.map { ($0.recordID, $0) }, uniquingKeysWith: { first, _ in first })
        categories = available.filter { $0["ledgerId"]?.string == ledgerID }
        let valid = Set(categories.map(\.recordID))
        var claimed = Set<String>()
        groups = input.groups.filter { $0.isLive && $0["ledgerId"]?.string == ledgerID }
            .sorted { ($0["order"]?.number ?? 0) < ($1["order"]?.number ?? 0) }
            .map { group in
                let ids = Set(group["categoryIds"]?.array?.compactMap(\.string) ?? [])
                let members = ids.intersection(valid).subtracting(claimed)
                claimed.formUnion(members)
                return Group(id: group.recordID, name: group["name"]?.string ?? "", members: members)
            }
        entries = input.rows.filter(\.isLive)
    }

    func matches(_ query: String, _ filters: SearchFilters) -> [Fields] {
        guard !query.isEmpty || filters.active else { return [] }
        let term = query.lowercased()
        let minimum = filters.start?.start ?? .min
        let end = filters.end.map { $0.start + 86_399_999 } ?? .max
        let group = groups.first { $0.id == filters.group }
        let number = filters.hasAmount ? InputAmount.decimal(filters.amount) : nil
        return entries.filter { row in
            if !filters.allBooks && row["ledgerId"]?.string != ledgerID { return false }
            guard let ms = row["date"]?.millis, ms >= minimum && ms <= end else { return false }
            if let type = filters.type, row["type"]?.string != type.rawValue { return false }
            let category = row["categoryId"]?.string ?? ""
            if !filters.allBooks {
                if let id = filters.category, category != id { return false }
                if let group, !group.members.contains(category) { return false }
            }
            let amount = row["amount"]?.number ?? 0
            if let number {
                if filters.comparison == .gt && amount <= number { return false }
                if filters.comparison == .lt && amount >= number { return false }
            }
            let hasImage = !(row["attachments"]?.array ?? []).isEmpty
            if filters.image != .all && (filters.image == .hasImage) != hasImage { return false }
            if term.isEmpty { return true }
            return (row["note"]?.string ?? "").lowercased().contains(term)
                || NSDecimalNumber(decimal: amount).stringValue.contains(term)
                || (categoryByID[category]?["name"]?.string ?? "").lowercased().contains(term)
        }.sorted { ($0["date"]?.millis ?? 0) > ($1["date"]?.millis ?? 0) }
    }
}
