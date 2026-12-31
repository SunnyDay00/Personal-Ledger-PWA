import Foundation

extension CategoryCatalog {
    struct MergePlan {
        var edits: [LocalEdit] = []
        var result = CategoryResult()
        var revision: Int64
        mutating func after(_ previous: Int64) throws {
            guard previous < Int64.max else { throw LedgerFailure.invalidRecord }
            revision = max(revision, previous + 1)
        }
    }

    private struct MergeKey: Hashable {
        let name: Name
        let kind: String
        init(_ category: Fields) {
            name = Name(category)
            kind = name.type == "trade" ? category.text("tradeItemType", "normal") : ""
        }
    }

    /// Legacy cleanup also considered ledger-less categories. Never claim a record
    /// still referenced outside this book. Normal inventory and card keys cannot mix.
    private func duplicates(transactions: [Fields], groups: [Fields], rules: [Fields], plan: inout MergePlan)
        throws -> [String: String]
    {
        var foreign = Set<String>()
        for row in transactions where row.text("ledgerId") != id { foreign.insert(row.text("categoryId")) }
        for rule in rules where rule.text("ledgerId") != id { foreign.insert(rule.text("categoryId")) }
        for group in groups where group.text("ledgerId") != id {
            foreign.formUnion(group["categoryIds"]?.array?.compactMap(\.string) ?? [])
        }
        var mapping: [String: String] = [:]
        let active =
            items
            + orphans.filter {
                trading ? $0.text("type") == "trade" : ["expense", "income"].contains($0.text("type"))
            }
        let byName = Dictionary(grouping: active, by: Name.init)
        for rows in byName.values where rows.count > 1 {
            let allowed = rows.filter { !foreign.contains($0.text("id")) }
            let compatible = Dictionary(grouping: allowed, by: MergeKey.init)
            plan.result.protectedDuplicates += rows.count - allowed.count + max(0, compatible.count - 1)
            for bucket in compatible.values where bucket.count > 1 {
                let ordered = bucket.sorted { a, b in
                    let localA = a.text("ledgerId") == id
                    let localB = b.text("ledgerId") == id
                    if localA != localB { return localA }
                    return a.updated > b.updated
                }
                guard let first = ordered.first else { continue }
                let target = try first.required("id")
                if first.text("ledgerId").isEmpty {
                    plan.edits.append(LocalEdit(.categories, id: target, changes: ["ledgerId": .string(id)]))
                }
                for row in ordered.dropFirst() { mapping[try row.required("id")] = target }
            }
        }
        return mapping
    }

    func mergePlan(
        _ action: CategoryChange, transactions: [Fields], groups allGroups: [Fields], settings: Fields,
        at time: Int64
    ) throws -> MergePlan {
        var plan = MergePlan(revision: time)
        let rules = settings.list("autoRecords")
        guard (settings["autoRecords"] ?? .array([])).array?.count == rules.count,
            (settings["categoryNotes"] ?? .object([:])).object != nil
        else { throw CategoryIssue.invalidSettings }
        let mapping: [String: String]
        switch action {
        case .transfer(let source, let target):
            guard targets(for: source).contains(where: { $0.text("id") == target }) else {
                throw CategoryIssue.target
            }
            mapping = [source: target]
        case .clean:
            guard hasDuplicates else { throw CategoryIssue.changed }
            mapping = try duplicates(transactions: transactions, groups: allGroups, rules: rules, plan: &plan)
        default: throw CategoryIssue.changed
        }
        guard !mapping.isEmpty else { return plan }
        let destinations = Set(mapping.values)
        let affected = Set(mapping.keys).union(destinations)
        let categories = items + orphans
        try plan.after(settings["settingsUpdatedAt"]?.millis ?? 0)
        for category in categories where affected.contains(category.text("id")) {
            try plan.after(category.updated)
        }
        for group in allGroups where group.text("ledgerId") == id { try plan.after(group.updated) }
        for row in transactions where row.text("ledgerId") == id && affected.contains(row.text("categoryId")) {
            try plan.after(row.updated)
        }
        for rule in rules where rule.text("ledgerId") == id && mapping[rule.text("categoryId")] != nil {
            try plan.after(rule.updated)
        }

        // Keep tombstones as tombstones. Only the category reference and revision change.
        var keys: [String: [String: String]] = [:]
        for row in transactions where row.text("ledgerId") == id {
            let source = row.text("categoryId")
            let target = mapping[source] ?? source
            guard destinations.contains(target) else { continue }
            if trading && !row.deleted {
                for key in row.list("tradeKeys") {
                    let value = key.text("value")
                    if let other = keys[target]?[value], other != source { throw CategoryIssue.duplicateKey }
                    keys[target, default: [:]][value] = source
                }
            }
            guard source != target else { continue }
            plan.edits.append(
                LocalEdit(.transactions, id: try row.required("id"), changes: ["categoryId": .string(target)]))
            if !row.deleted { plan.result.moved += 1 }
        }

        // Existing ownership wins. An unassigned destination inherits at most one group.
        var assigned = owners
        var seen = Set<String>()
        for group in groups {
            let key = try group.required("id")
            var next: [String] = []
            for old in members[key] ?? [] {
                let target = mapping[old] ?? old
                if let owner = assigned[target], owner != key { continue }
                guard seen.insert(target).inserted else { continue }
                assigned[target] = key
                next.append(target)
            }
            if group["categoryIds"] != .strings(next) {
                plan.edits.append(LocalEdit(.categoryGroups, id: key, changes: ["categoryIds": .strings(next)]))
            }
        }
        var updates: Fields = [:]
        var updatedRules = rules
        for index in rules.indices where rules[index].text("ledgerId") == id {
            guard let target = mapping[rules[index].text("categoryId")] else { continue }
            updatedRules[index]["categoryId"] = .string(target)
            updatedRules[index]["updatedAt"] = .number(Decimal(plan.revision))
        }
        if updatedRules != rules { updates["autoRecords"] = .records(updatedRules) }
        var notes = settings["categoryNotes"]?.object ?? [:]
        let previous = notes
        for category in categories {
            let source = category.text("id")
            guard let target = mapping[source] else { continue }
            if let values = notes.removeValue(forKey: source) {
                guard let incoming = values.array, let existing = (notes[target] ?? .array([])).array else {
                    throw CategoryIssue.invalidSettings
                }
                var unique = Set<String>()
                var combined: [String] = []
                for item in existing + incoming {
                    guard let text = item.string else { throw CategoryIssue.invalidSettings }
                    if unique.insert(text).inserted { combined.append(text) }
                }
                notes[target] = .strings(Array(combined.prefix(10)))
            }
            // Supplying ledgerId also makes a legacy orphan's deletion syncable.
            plan.edits.append(
                LocalEdit(.categories, id: source, changes: ["ledgerId": .string(id), "isDeleted": .bool(true)]))
            plan.result.removed += 1
        }
        if notes != previous { updates["categoryNotes"] = .object(notes) }
        if !updates.isEmpty { plan.edits.append(LocalEdit(.settings, id: "main", changes: updates)) }
        return plan
    }
}
