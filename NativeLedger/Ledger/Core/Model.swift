import Foundation

typealias Stamp = Int64
func nowMS() -> Stamp { Stamp(Date().timeIntervalSince1970 * 1000) }
func uid() -> String { UUID().uuidString.lowercased() }
extension Date {
    var ms: Stamp { Stamp((timeIntervalSince1970 * 1000).rounded()) }
    init(ms: Stamp) { self.init(timeIntervalSince1970: Double(ms) / 1000) }
}
extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var number: Decimal? {
        let s = trimmed.replacingOccurrences(of: "，", with: ".").replacingOccurrences(of: ",", with: ".")
        guard s.range(of: #"^[0-9]{1,14}(\.[0-9]{1,10})?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))
    }
}
extension Decimal {
    func rounded(_ precision: Int = 2) -> Decimal {
        var raw = self, result = Decimal()
        NSDecimalRound(&result, &raw, precision, .plain)
        return result
    }
    var text: String { NSDecimalNumber(decimal: self).stringValue }
    var double: Double { NSDecimalNumber(decimal: self).doubleValue }
}
struct LedgerError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
protocol Record: Codable, Identifiable, Equatable where ID == String {
    var id: String { get set }
    var updatedAt: Stamp? { get set }
    var isDeleted: Bool? { get set }
}
extension Record {
    var active: Bool { isDeleted != true }
    mutating func touch(_ stamp: Stamp = nowMS()) {
        updatedAt = max(stamp, (updatedAt ?? 0) + 1)
    }
}
extension Array where Element: Record {
    var live: [Element] { filter(\.active) }
    mutating func put(_ record: Element) {
        var value = record
        if let i = firstIndex(where: { $0.id == value.id }) {
            value.updatedAt = self[i].updatedAt
            value.touch()
            self[i] = value
        } else {
            value.touch()
            append(value)
        }
    }
    mutating func modify(_ ids: Set<String>, _ change: (inout Element) -> Void) {
        for i in indices where ids.contains(self[i].id) {
            change(&self[i])
            self[i].touch()
        }
    }
    mutating func merge(_ incoming: [Element]) {
        var positions = Dictionary(uniqueKeysWithValues: enumerated().map { ($1.id, $0) })
        for value in incoming {
            if let i = positions[value.id] {
                let a = value.updatedAt ?? 0, b = self[i].updatedAt ?? 0
                if a > b || (a == b && !value.active) { self[i] = value }
            } else {
                positions[value.id] = count
                append(value)
            }
        }
    }
}
struct Book: Record {
    var id = uid()
    var name: String
    var themeColor = "#007AFF"
    var ledgerType: String? = "accounting"
    var displayCurrency: String? = "CNY"
    var createdAt = nowMS()
    var updatedAt: Stamp?
    var isDeleted: Bool?
    var trading: Bool { ledgerType == "trading" }
    var currency: String { displayCurrency ?? "CNY" }
}
struct Category: Record {
    var id = uid()
    var ledgerId: String?
    var name: String
    var icon = "Circle"
    var type: String
    var tradeItemType: String?
    var buyFeeRate: Decimal?
    var sellFeeRate: Decimal?
    var buyCurrency: String?
    var sellCurrency: String?
    var isCustom: Bool?
    var order = 0
    var updatedAt: Stamp?
    var isDeleted: Bool?
    var card: Bool { tradeItemType == "cardKey" }
}
struct CategoryGroup: Record {
    var id = uid()
    var ledgerId: String?
    var name: String
    var categoryIds: [String] = []
    var order = 0
    var updatedAt: Stamp?
    var isDeleted: Bool?
}
struct Allocation: Codable, Equatable {
    var buyTransactionId: String
    var quantity: Decimal
}
struct CardKey: Codable, Equatable, Identifiable {
    var id = uid()
    var value: String
}
struct KeySale: Codable, Equatable {
    var buyTransactionId: String
    var keyId: String
    var value: String
}
struct Entry: Record {
    var id = uid()
    var ledgerId: String
    var amount: Decimal
    var type: String
    var categoryId: String
    var date = nowMS()
    var note = ""
    var attachments: [String] = []
    var createdAt = nowMS()
    var updatedAt: Stamp?
    var isDeleted: Bool?
    var currencyCode: String?
    var originalAmount: Decimal?
    var originalGrossAmount: Decimal?
    var exchangeRateToCny: Decimal?
    var exchangeRateUpdatedAt: Stamp?
    var exchangeRateSource: String?
    var tradeAction: String?
    var tradeQuantity: Decimal?
    var tradeGrossAmount: Decimal?
    var tradeFeeRate: Decimal?
    var tradeFeeAmount: Decimal?
    var tradeAllocations: [Allocation]?
    var tradeKeys: [CardKey]?
    var tradeKeyAllocations: [KeySale]?
    var income: Bool { type == "income" }
    var time: Date { Date(ms: date) }
}
struct Target: Codable, Equatable {
    var expense: Decimal = 0
    var income: Decimal = 0
}
struct Budget: Codable, Equatable {
    var enabled = false
    var displayType = "month"
    var notifyThreshold = 80
    var targets = ["week":Target(expense: 1000), "month":Target(expense: 5000), "year":Target(expense: 60000)]
}
struct Schedule: Codable, Equatable {
    var kind = "monthly"
    var time = "08:00"
    var weekdays: [Int]? = [1]
    var dayOfMonth: Int? = 1
}
struct Rule: Codable, Equatable, Identifiable {
    var id = uid()
    var name: String
    var icon = "Clock"
    var enabled = true
    var ledgerId: String
    var type: String
    var categoryId: String
    var amount: Decimal
    var schedule = Schedule()
    var lastRunAt: Stamp?
    var createdAt = nowMS()
    var updatedAt: Stamp?
}
struct Shortcut: Codable, Equatable, Identifiable {
    var id = uid()
    var title: String
    var ledgerId: String
    var type: String
    var order: Int
    var updatedAt: Stamp?
}
struct Preferences: Codable, Equatable {
    var themeMode: String? = "auto"
    var customThemeColor: String?
    var enableAnimations: Bool?
    var enableSound: Bool?
    var enableHaptics: Bool?
    var hapticStrength: Int?
    var fontContrast: String?
    var budget: Budget?
    var categoryRows: Int?
    var categoryGroupVisibility: [String:Bool]?
    var categoryNotes: [String:[String]]?
    var searchHistory: [String]?
    var defaultLedgerId: String?
    var homeQuickActions: [Shortcut]?
    var autoRecords: [Rule]?
    var settingsUpdatedAt: Stamp?
    var backupReminderDays: Int?
    var backupIntervalDays: Int?
    var backupAutoEnabled: Bool?
    var lastBackupTime: Stamp?
    var syncDebounceSeconds: Int?
    var versionCheckIntervalFg: Int?
    var imageCacheLimit: Int?
    var keypadHeight: Int?
}
struct Rates: Codable, Equatable {
    var rates: [String:Decimal] = ["CNY":1]
    var fetchedAt: Stamp = 0
    var provider = "local"
    var baseCode = "CNY"
}
struct Snapshot: Codable, Equatable {
    var ledgers: [Book] = []
    var categories: [Category] = []
    var categoryGroups: [CategoryGroup] = []
    var transactions: [Entry] = []
    var settings = Preferences()
    var currentLedgerId = ""
    var exchangeRates: Rates?
    // Only native full backups embed media. PWA exports contain references.
    var media: [String:Data]?
    var books: [Book] { ledgers.live.sorted { $0.createdAt < $1.createdAt } }
    var book: Book {
        books.first { $0.id == currentLedgerId } ?? books.first ?? Book(id: "", name: "新建账本")
    }
    var items: [Entry] { transactions.filter { $0.active && $0.ledgerId == currentLedgerId } }
    var labels: [Category] {
        categories.filter { $0.active && $0.ledgerId == currentLedgerId }.sorted { $0.order < $1.order }
    }
    var groups: [CategoryGroup] {
        categoryGroups.filter { $0.active && $0.ledgerId == currentLedgerId }.sorted { $0.order < $1.order }
    }
    func display(_ amount: Decimal) -> String {
        let rate = exchangeRates?.rates[book.currency] ?? 0
        let code = rate > 0 ? book.currency : "CNY"
        return (amount * (rate > 0 ? rate : 1)).formatted(.currency(code: code).precision(.fractionLength(2)).locale(Locale(identifier: "zh_CN")))
    }
    mutating func selectValidBook() {
        if !books.contains(where: { $0.id == currentLedgerId }) {
            currentLedgerId = books.first { $0.id == settings.defaultLedgerId }?.id ?? books.first?.id ?? ""
        }
    }
    mutating func create(_ ledger: Book) {
        ledgers.put(ledger)
        currentLedgerId = ledger.id
        for (index, seed) in seeds.enumerated() where (seed.2 == "trade") == ledger.trading {
            categories.put(Category(ledgerId: ledger.id, name: seed.0, icon: seed.1, type: seed.2, order: index))
        }
    }
    mutating func transfer(_ source: Category, to target: Category) throws {
        guard source.id != target.id, source.type == target.type, source.ledgerId == target.ledgerId,
              source.card == target.card, source.active, target.active, source.ledgerId == currentLedgerId else { throw LedgerError("请选择同类型的目标分类") }
        for i in transactions.indices where transactions[i].ledgerId == currentLedgerId && transactions[i].categoryId == source.id {
            transactions[i].categoryId = target.id
            transactions[i].touch()
        }
        var rules = settings.autoRecords ?? []
        for i in rules.indices where rules[i].ledgerId == currentLedgerId && rules[i].categoryId == source.id {
            rules[i].categoryId = target.id
            rules[i].updatedAt = nowMS()
        }
        if var notes = settings.categoryNotes, let previous = notes.removeValue(forKey:source.id) {
            var combined = notes[target.id] ?? []
            for note in previous where !combined.contains(note) { combined.append(note) }
            notes[target.id] = Array(combined.prefix(10))
            settings.categoryNotes = notes
        }
        if !groups.contains(where: { $0.categoryIds.contains(target.id) }),
           let index = categoryGroups.firstIndex(where: { $0.active && $0.ledgerId == currentLedgerId && $0.categoryIds.contains(source.id) }) {
            categoryGroups[index].categoryIds.append(target.id)
        }
        settings.autoRecords = rules
        removeCategory(source.id)
    }
    mutating func removeCategory(_ id: String) {
        categories.modify([id]) { $0.isDeleted = true }
        for i in categoryGroups.indices where categoryGroups[i].categoryIds.contains(id) {
            categoryGroups[i].categoryIds.removeAll { $0 == id }
            categoryGroups[i].touch()
        }
    }
    mutating func saveGroup(_ group: CategoryGroup) {
        let selected = Set(group.categoryIds)
        for i in categoryGroups.indices where categoryGroups[i].id != group.id &&
            categoryGroups[i].ledgerId == group.ledgerId && !selected.isDisjoint(with: categoryGroups[i].categoryIds) {
            categoryGroups[i].categoryIds.removeAll { selected.contains($0) }
            categoryGroups[i].touch()
        }
        categoryGroups.put(group)
    }
    mutating func merge(_ other: Snapshot) {
        ledgers.merge(other.ledgers)
        categories.merge(other.categories)
        categoryGroups.merge(other.categoryGroups)
        transactions.merge(other.transactions)
        if (other.settings.settingsUpdatedAt ?? 0) > (settings.settingsUpdatedAt ?? 0) {
            let history = settings.searchHistory
            settings = other.settings
            settings.searchHistory = history
        }
        selectValidBook()
    }
}
extension Array where Element == Entry {
    var totals: Target {
        reduce(into: Target()) { sum, row in
            if row.income { sum.income += row.amount } else { sum.expense += row.amount }
        }
    }
}
enum Period: String, CaseIterable, Identifiable {
    case week, month, year
    var id: String { rawValue }
    var title: String { self == .week ? "周" : self == .month ? "月" : "年" }
    var component: Calendar.Component { self == .week ? .weekOfYear : self == .month ? .month : .year }
    static var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.firstWeekday = 2
        return value
    }
    func bounds(_ date: Date) -> DateInterval {
        Self.calendar.dateInterval(of: component, for: date) ?? DateInterval(start: date, duration: 0)
    }
    func rows(_ entries: [Entry], _ date: Date) -> [Entry] {
        let range = bounds(date)
        return entries.filter { $0.date >= range.start.ms && $0.date < range.end.ms }
    }
}
