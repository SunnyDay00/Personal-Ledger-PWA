import Foundation

extension CategoryCatalog {
    private func fee(_ text: String) throws -> LedgerValue {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        if value.isEmpty { return .number(0) }
        guard value.range(of: #"^(?:[0-9]+\.?[0-9]*|\.[0-9]+)$"#, options: .regularExpression) != nil,
            let number = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")),
            !number.isNaN, number >= 0
        else { throw CategoryIssue.rate }
        return .number(number)
    }

    func saveCategory(_ draft: CategoryDraft) throws -> LocalEdit {
        guard !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CategoryIssue.name }
        guard trading ? draft.type == "trade" : ["expense", "income"].contains(draft.type),
            !draft.icon.isEmpty
        else { throw CategoryIssue.changed }
        var values: Fields = ["name": .string(draft.name), "icon": .string(draft.icon)]
        let key = draft.id ?? UUID().uuidString.lowercased()
        if let original = draft.id {
            guard let old = items.first(where: { $0.text("id") == original }), old.text("type") == draft.type
            else {
                throw CategoryIssue.changed
            }
            if trading, (records[original] ?? 0) > 0, (old.text("tradeItemType") == "cardKey") != draft.cardKey {
                throw CategoryIssue.locked
            }
        } else {
            let last = categories(draft.type).map { $0["order"]?.millis ?? 0 }.max() ?? -1
            guard last < Int64.max else { throw LedgerFailure.invalidRecord }
            values["order"] = .number(Decimal(max(0, last + 1)))
            values["isCustom"] = .bool(true)
            values["ledgerId"] = .string(id)
            values["type"] = .string(draft.type)
            values["isDeleted"] = .bool(false)
        }
        if trading {
            guard LedgerCurrencies.names[draft.buyCurrency] != nil,
                LedgerCurrencies.names[draft.sellCurrency] != nil
            else {
                throw CategoryIssue.currency
            }
            values["tradeItemType"] = .string(draft.cardKey ? "cardKey" : "normal")
            values["buyCurrency"] = .string(draft.buyCurrency)
            values["sellCurrency"] = .string(draft.sellCurrency)
            values["buyFeeRate"] = try fee(draft.buyRate)
            values["sellFeeRate"] = try fee(draft.sellRate)
        }
        return LocalEdit(.categories, id: key, changes: values)
    }

    /// Canonicalize legacy multiple memberships before replacing the edited group.
    /// Removing a member must not restore a stale second owner.
    func saveGroup(_ draft: CategoryGroupDraft) throws -> [LocalEdit] {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CategoryIssue.groupName }
        guard !trading, draft.id == nil || groups.contains(where: { $0["id"]?.string == draft.id }) else {
            throw CategoryIssue.changed
        }
        let key = draft.id ?? UUID().uuidString.lowercased()
        let available = Set(items.map { $0.text("id") })
        var seen = Set<String>()
        let ids = draft.members.filter { available.contains($0) && seen.insert($0).inserted }
        for cat in ids {
            if let other = owners[cat], other != key { throw CategoryIssue.taken }
        }
        var group: Fields = ["name": .string(name), "categoryIds": .strings(ids), "isDeleted": .bool(false)]
        if draft.id == nil {
            group["ledgerId"] = .string(id)
            group["order"] = .count(groups.count)
        }
        var changes = [LocalEdit(.categoryGroups, id: key, changes: group)]
        for row in groups where row.text("id") != key {
            let other = row.text("id")
            let normalized = LedgerValue.strings(members[other] ?? [])
            if normalized != row["categoryIds"] {
                changes.append(LocalEdit(.categoryGroups, id: other, changes: ["categoryIds": normalized]))
            }
        }
        return changes
    }

    func orderedEdits(_ rows: [Fields], table: LocalTable, normalizeGroups: Bool = false) -> [LocalEdit] {
        rows.enumerated().map { position, row in
            let key = row.text("id")
            var values: Fields = ["order": .count(position)]
            if normalizeGroups { values["categoryIds"] = .strings(members[key] ?? []) }
            return LocalEdit(table, id: key, changes: values)
        }
    }
}

extension LedgerDatabase {
    /// Compare the catalog the user actually saw, then commit all rows and outbox items together.
    public func changeCategories(_ action: CategoryChange, in expected: CategoryCatalog, at time: Int64) throws
        -> CategoryResult
    {
        let dataset = try activeID()
        return try storage.transaction {
            try Task.checkCancellation()
            let book = expected.book
            _ = try checkedBook(book, dataset: dataset)
            if let selected = try storage.records(dataset, .preferences, id: "lastLedgerId").first?.value["raw"]?
                .string,
                selected != expected.id,
                let other = try storage.records(dataset, .ledgers, id: selected).first,
                !CloudFormat.local(other.value, table: .ledgers).deleted
            {
                throw CategoryIssue.changed
            }
            let settings = try rawSettings(dataset)
            let allGroups = try rows(.categoryGroups)
            let transactions = try rows(.transactions)
            let current = try CategoryCatalog(
                book: book, categories: rows(.categories), groups: allGroups,
                transactions: transactions, settings: settings)
            guard current == expected else { throw CategoryIssue.changed }
            let groupIDs = Set(current.groups.map { $0.text("id") })
            var changes: [LocalEdit]
            var result = CategoryResult()
            var revision = time
            switch action {
            case .initialize:
                guard current.items.isEmpty else { throw CategoryIssue.changed }
                changes = LedgerTemplates.categories(
                    ledgerID: current.id, kind: current.trading ? .trading : .accounting, at: time)
            case .save(let draft):
                changes = [try current.saveCategory(draft)]
            case .group(let draft):
                changes = try current.saveGroup(draft)
            case .moveGroup(let key, let up):
                var list = current.groups
                guard !current.trading, let index = list.firstIndex(where: { $0.text("id") == key }) else {
                    throw CategoryIssue.changed
                }
                let other = index + (up ? -1 : 1)
                guard list.indices.contains(other) else { throw CategoryIssue.changed }
                list.swapAt(index, other)
                changes = current.orderedEdits(list, table: .categoryGroups, normalizeGroups: true)
            case .visibility(let key):
                guard !current.trading, groupIDs.contains(key) else { throw CategoryIssue.changed }
                guard
                    settings["categoryGroupVisibility"] == nil
                        || settings["categoryGroupVisibility"]?.object != nil
                else {
                    throw CategoryIssue.invalidSettings
                }
                var flags = settings["categoryGroupVisibility"]?.object ?? [:]
                flags[key] = .bool(current.hidden.contains(key))
                changes = [LocalEdit(.settings, id: "main", changes: ["categoryGroupVisibility": .object(flags)])]
            case .removeGroups(let keys):
                guard !current.trading, !keys.isEmpty, Set(keys).count == keys.count,
                    Set(keys).isSubset(of: groupIDs)
                else {
                    throw CategoryIssue.changed
                }
                changes = keys.map { LocalEdit(.categoryGroups, id: $0, changes: ["isDeleted": .bool(true)]) }
            case .move(let key, let target, let ungrouped):
                let list = try current.reordered(key, over: target, onlyUngrouped: ungrouped)
                changes = current.orderedEdits(list, table: .categories)
            case .remove(let key):
                guard current.items.contains(where: { $0.text("id") == key }) else { throw CategoryIssue.changed }
                guard (settings["autoRecords"] ?? .array([])).array?.count == settings.list("autoRecords").count
                else {
                    throw CategoryIssue.invalidSettings
                }
                guard !current.requiresTransfer(key) else { throw CategoryIssue.inUse }
                changes = [LocalEdit(.categories, id: key, changes: ["isDeleted": .bool(true)])]
            case .transfer, .clean:
                let merge = try current.mergePlan(
                    action, transactions: transactions, groups: allGroups, settings: settings, at: time)
                changes = merge.edits
                result = merge.result
                revision = merge.revision
            }
            if changes.contains(where: { $0.table == .categoryGroups }) {
                for group in allGroups where group.text("ledgerId") == current.id {
                    guard group.updated < Int64.max else { throw LedgerFailure.invalidRecord }
                    revision = max(revision, group.updated + 1)
                }
            }
            // New keys are random. Never overwrite a record, including one in a different ledger.
            for change in changes
            where change.changes["ledgerId"] != nil && change.changes["isDeleted"] == .bool(false) {
                guard try storage.records(dataset, change.table, id: change.id).isEmpty else {
                    throw CategoryIssue.changed
                }
            }
            try Task.checkCancellation()
            try writeValidated(changes, dataset: dataset, time: revision, logOperations: false)
            try recordCategoryChange(
                action, catalog: current, changes: changes, result: result, dataset: dataset, time: revision)
            try Task.checkCancellation()
            return result
        }
    }

    /// History represents what the user did, rather than every row in a reorder or transfer.
    private func recordCategoryChange(
        _ action: CategoryChange, catalog: CategoryCatalog, changes: [LocalEdit],
        result: CategoryResult, dataset: String, time: Int64
    ) throws {
        guard let first = changes.first else { return }
        let items = catalog.items + catalog.orphans + catalog.groups
        func name(_ key: String) -> String { items.first { $0.text("id") == key }?.text("name") ?? key }
        func kind(_ type: String) -> String { type == "trade" ? "类目" : (type == "income" ? "收入" : "支出") }
        func log(_ type: String, _ target: String, _ details: String) throws {
            let key = UUID().uuidString
            let data: Fields = [
                "id": .string(key), "ledgerId": .string(catalog.id), "timestamp": .number(Decimal(time)),
                "type": .string(type), "targetId": .string(target), "details": .string(details),
            ]
            try storage.save(dataset, .operationLogs, SourceRecord(id: key, value: data))
        }
        switch action {
        case .move(let source, _, _):
            let type = catalog.items.first { $0.text("id") == source }?.text("type") ?? "expense"
            try log("edit", "category-order:\(catalog.id):\(type)", "调整\(kind(type))分类排序，共 \(changes.count) 项")
        case .moveGroup:
            try log("edit", "category-group-order:\(catalog.id)", "调整分类组排序，共 \(changes.count) 项")
        case .save(let draft):
            if let key = draft.id {
                try log("edit", key, "编辑分类：\(name(key))")
            } else {
                try log("add", first.id, "新增\(kind(draft.type))分类：\(draft.name)")
            }
        case .initialize:
            for edit in changes {
                try log("add", edit.id, "新增\(kind(edit.changes.text("type")))分类：\(edit.changes.text("name"))")
            }
        case .group(let draft):
            let title = first.changes.text("name")
            try log(draft.id == nil ? "add" : "edit", first.id, (draft.id == nil ? "新增分类组：" : "编辑分类组：") + title)
        case .removeGroups(let ids):
            for key in ids { try log("delete", key, "删除分类组：\(name(key))") }
        case .remove(let key):
            try log("delete", key, "删除分类：\(name(key))")
        case .transfer(let source, let target):
            try log("edit", source, "分类转移：\(name(source)) → \(name(target))，转移 \(result.moved) 条账目并删除原分类")
        case .clean:
            for edit in changes where edit.table == .categories && edit.changes.deleted {
                try log("delete", edit.id, "删除分类：\(name(edit.id))")
            }
        case .visibility: break
        }
    }
}
