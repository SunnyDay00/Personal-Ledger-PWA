import Foundation

public enum CategoryIssue: Error, LocalizedError, Equatable, Sendable {
    case changed, name, groupName, rate, currency, taken, locked, inUse, target, duplicateKey, invalidSettings
    public var errorDescription: String? {
        switch self {
        case .changed: "账本或分类状态已变化，请重新打开后操作。"
        case .name: "请输入分类名称"
        case .groupName: "请输入分组名称"
        case .rate: "请输入有效的非负手续费率"
        case .currency: "请选择有效的买入和卖出货币"
        case .taken: "该分类已归属其他分类组，请重新选择。"
        case .locked: "已有交易的买卖类目不能切换普通/卡密类型"
        case .inUse: "该分类已有账目或自动记录规则，请先转移。"
        case .target: "请选择当前账本中有效的目标分类"
        case .duplicateKey: "目标类目已有相同卡密，请先核对。未转移任何账目。"
        case .invalidSettings: "自动记录或备注数据异常，未修改分类。"
        }
    }
}

public struct CategoryDraft: Sendable {
    public let id: String?
    public let type: String
    public var name: String
    public var icon: String
    public var cardKey: Bool
    public var buyRate: String
    public var sellRate: String
    public var buyCurrency: String
    public var sellCurrency: String

    public init(type: String, original: Fields? = nil) {
        id = original?["id"]?.string
        self.type = original?["type"]?.string ?? type
        name = original?["name"]?.string ?? ""
        icon = original?["icon"]?.string ?? "Circle"
        cardKey = original?["tradeItemType"]?.string == "cardKey"
        buyRate = NSDecimalNumber(decimal: original?["buyFeeRate"]?.number ?? 0).stringValue
        sellRate = NSDecimalNumber(decimal: original?["sellFeeRate"]?.number ?? 0).stringValue
        buyCurrency = original?["buyCurrency"]?.string ?? "CNY"
        sellCurrency = original?["sellCurrency"]?.string ?? "CNY"
    }
}

public struct CategoryGroupDraft: Sendable {
    public let id: String?
    public var name: String
    public var members: [String]
    public init(id: String? = nil, name: String = "", members: [String] = []) {
        self.id = id
        self.name = name
        self.members = members
    }
}

public enum CategoryChange: Sendable {
    case save(CategoryDraft)
    case group(CategoryGroupDraft)
    case moveGroup(String, up: Bool)
    case visibility(String)
    case removeGroups([String])
    case move(String, over: String, onlyUngrouped: Bool)
    case remove(String)
    case transfer(String, to: String)
    case initialize, clean
}

public struct CategoryResult: Sendable {
    public var removed = 0
    public var moved = 0
    public var protectedDuplicates = 0
}

/// Captures only the current ledger's catalog, membership and reference counts.
/// The editor never receives the full automatic rules or other account settings.
public struct CategoryCatalog: Sendable, Equatable {
    public let book: Fields
    public let items: [Fields]
    public let groups: [Fields]
    public let owners: [String: String]
    public let members: [String: [String]]
    public let records: [String: Int]
    public let rules: [String: Int]
    public let hidden: Set<String>
    let orphans: [Fields]
    public var id: String { book.text("id") }
    public var trading: Bool { book.tradeBook }

    init(book: Fields, categories: [Fields], groups: [Fields], transactions: [Fields], settings: Fields) {
        self.book = book
        let ledger = book.text("id")
        func scoped(_ rows: [Fields]) -> [Fields] {
            rows.filter { !$0.deleted && $0.text("ledgerId") == ledger }
                .sorted { ($0["order"]?.number ?? 0) < ($1["order"]?.number ?? 0) }
        }
        items = scoped(categories)
        orphans = categories.filter { !$0.deleted && $0.text("ledgerId").isEmpty }
        self.groups = scoped(groups)
        let valid = Set(items.map { $0.text("id") })
        var assigned: [String: String] = [:]
        var membership: [String: [String]] = [:]
        var invisible = Set<String>()
        let visibility = settings["categoryGroupVisibility"]?.object ?? [:]
        for group in self.groups {
            let key = group.text("id")
            if visibility[key] == .bool(false) { invisible.insert(key) }
            membership[key] = (group["categoryIds"]?.array ?? []).compactMap { item in
                guard let id = item.string, valid.contains(id), assigned[id] == nil else { return nil }
                assigned[id] = key
                return id
            }
        }
        owners = assigned
        members = membership
        hidden = invisible
        var usage: [String: Int] = [:]
        for row in transactions where !row.deleted && row.text("ledgerId") == ledger {
            usage[row.text("categoryId"), default: 0] += 1
        }
        records = usage
        var references: [String: Int] = [:]
        for rule in settings.list("autoRecords") where rule.text("ledgerId") == ledger {
            references[rule.text("categoryId"), default: 0] += 1
        }
        rules = references
    }

    public func requiresTransfer(_ key: String) -> Bool {
        (records[key] ?? 0) > 0 || (rules[key] ?? 0) > 0
    }
    public func categories(_ type: String, ungrouped: Bool = false) -> [Fields] {
        items.filter { $0.text("type") == type && (!ungrouped || owners[$0.text("id")] == nil) }
    }
    public func targets(for source: String) -> [Fields] {
        guard let from = items.first(where: { $0.text("id") == source }) else { return [] }
        return items.filter {
            $0.text("id") != source && $0.text("type") == from.text("type")
                && (from.text("type") != "trade"
                    || from.text("tradeItemType", "normal") == $0.text("tradeItemType", "normal"))
        }
    }

    struct Name: Hashable {
        let type: String
        let name: String
        init(_ item: Fields) {
            type = item.text("type")
            name = item.text("name").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    public var hasDuplicates: Bool { Set(items.map(Name.init)).count != items.count }

    // Reinsert the visible items into their original slots, leaving hidden ones in place.
    func reordered(_ source: String, over target: String, onlyUngrouped: Bool) throws -> [Fields] {
        guard let row = items.first(where: { $0.text("id") == source }), source != target else {
            throw CategoryIssue.changed
        }
        let type = row.text("type")
        let all = categories(type)
        var visible = categories(type, ungrouped: onlyUngrouped)
        guard let start = visible.firstIndex(where: { $0.text("id") == source }),
            let end = visible.firstIndex(where: { $0.text("id") == target })
        else { throw CategoryIssue.changed }
        let moved = visible.remove(at: start)
        visible.insert(moved, at: end)
        var next = visible.makeIterator()
        return all.map { item in
            if onlyUngrouped && owners[item.text("id")] != nil { return item }
            return next.next() ?? item
        }
    }
}

extension LedgerDatabase {
    public func categoryCatalog(for book: Fields) throws -> CategoryCatalog {
        let dataset = try activeID()
        _ = try checkedBook(book, dataset: dataset)
        return try CategoryCatalog(
            book: book, categories: rows(.categories), groups: rows(.categoryGroups),
            transactions: rows(.transactions), settings: rawSettings(dataset))
    }
}
