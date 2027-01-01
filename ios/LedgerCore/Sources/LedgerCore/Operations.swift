import Foundation

public struct LocalEdit: Sendable {
    public let table: LocalTable
    public let id: String
    public let changes: Fields
    public init(_ table: LocalTable, id: String, changes: Fields) {
        self.table = table
        self.id = id
        self.changes = changes
    }
}

extension LocalTable {
    var entity: String? {
        switch self {
        case .ledgers: return "ledger"
        case .transactions: return "transaction"
        case .categoryGroups: return "categoryGroup"
        case .categories: return "category"
        case .settings: return "settings"
        default: return nil
        }
    }
}

extension LedgerDatabase {
    /// One local commit for a whole batch. Import never uses this path: users'
    /// historical records must retain old timestamps and pending operations.
    public func apply(_ edits: [LocalEdit], at time: Int64) throws {
        let dataset = try activeID()
        try storage.transaction { try writeValidated(edits, dataset: dataset, time: time) }
    }

    /// Called only inside a storage transaction, including entry saves with images.
    func writeValidated(
        _ edits: [LocalEdit], dataset: String, time: Int64, logOnly: LocalTable? = nil,
        logOperations: Bool = true
    ) throws {
        for edit in edits {
            try persist(
                edit, dataset: dataset, now: time,
                logOperation: logOperations && (logOnly == nil || edit.table == logOnly))
        }
        try validateEdits(edits, dataset: dataset)
    }

    private func validateEdits(_ edits: [LocalEdit], dataset: String) throws {
        func stored(_ table: LocalTable, id: String) throws -> Fields? {
            try storage.records(dataset, table, id: id).first.map { CloudFormat.local($0.value, table: table) }
        }
        var affected = Set<String>()
        for edit in edits where edit.table == .transactions {
            guard let tx = try storage.records(dataset, .transactions, id: edit.id).first?.value else {
                throw LedgerFailure.invalidRecord
            }
            let ledger = try tx.required("ledgerId")
            affected.insert(ledger)
            if !tx.deleted {
                let category = try tx.required("categoryId")
                guard let book = try stored(.ledgers, id: ledger), !book.deleted,
                    let cat = try stored(.categories, id: category),
                    !cat.deleted, cat["ledgerId"] == .string(ledger),
                    tx["type"] == .string("expense") || tx["type"] == .string("income"),
                    tx["date"]?.millis != nil, let amount = tx["amount"]?.number
                else {
                    throw LedgerFailure.invalidRecord
                }
                if book["ledgerType"] == .string("trading") {
                    guard amount >= 0, cat["type"] == .string("trade"),
                        (tx["tradeQuantity"]?.number ?? 0) > 0
                    else { throw LedgerFailure.invalidRecord }
                } else if amount <= 0 || cat["type"] != tx["type"] {
                    throw LedgerFailure.invalidRecord
                }
            }
        }
        for ledger in affected {
            let book = try stored(.ledgers, id: ledger)
            if book?["ledgerType"] == .string("trading") {
                let stock = try LedgerMath.inventory(rows(.transactions), ledgerID: ledger)
                guard stock.missing.isEmpty else { throw LedgerFailure.incompleteInventory }
            }
        }
    }

    private func persist(
        _ edit: LocalEdit, dataset: String, now: Int64, logOperation: Bool = true, logDetails: String? = nil
    ) throws {
        guard let kind = edit.table.entity, !edit.id.isEmpty, now > 0 else { throw LedgerFailure.invalidRecord }
        let previous = try storage.records(dataset, edit.table, id: edit.id).first?.value ?? [:]
        var value = CloudFormat.local(previous, table: edit.table)
        let queueID = kind + ":" + edit.id
        let waiting = try storage.records(dataset, .syncQueue, id: queueID).first?.value
        let stamp = edit.table == .settings ? value["value"]?.object?["settingsUpdatedAt"]?.millis : value.updated
        let old = max(stamp ?? 0, waiting?.updated ?? 0)
        guard old < Int64.max else { throw LedgerFailure.invalidRecord }
        let revision = LedgerValue.number(Decimal(max(now, old + 1)))
        if edit.table == .settings {
            guard edit.id == "main", Set(edit.changes.keys).isSubset(of: CloudFormat.settingsKeys) else {
                throw LedgerFailure.invalidRecord
            }
            var settings = value["value"]?.object ?? [:]
            settings.merge(edit.changes) { _, new in new }
            settings["settingsUpdatedAt"] = revision
            value = ["key": .string("main"), "value": .object(settings)]
        } else {
            if edit.table == .transactions, let original = value["ledgerId"],
                let destination = edit.changes["ledgerId"], destination != original
            {
                throw LedgerFailure.invalidRecord
            }
            value.merge(edit.changes) { _, new in new }
            value["id"] = .string(edit.id)
            value["updatedAt"] = revision
            if edit.table == .transactions || edit.table == .ledgers {
                value["createdAt"] = value["createdAt"] ?? .number(Decimal(now))
            }
        }
        try storage.save(dataset, edit.table, SourceRecord(id: edit.id, value: value))
        let task: Fields = [
            "id": .string(queueID), "entityId": .string(edit.id), "entityType": .string(kind),
            "updatedAt": revision, "createdAt": .number(Decimal(now)),
            "operation": .string(value.deleted ? "delete" : "upsert"),
        ]
        try storage.save(dataset, .syncQueue, SourceRecord(id: queueID, value: task))
        guard logOperation else { return }
        let logID = UUID().uuidString
        var log: Fields = [
            "id": .string(logID), "timestamp": .number(Decimal(now)), "targetId": .string(edit.id),
            "type": .string(value.deleted ? "delete" : (previous.isEmpty ? "add" : "edit")),
        ]
        log["ledgerId"] = value["ledgerId"] ?? .string(edit.table == .ledgers ? edit.id : "System")
        if let logDetails { log["details"] = .string(logDetails) }
        if edit.table == .ledgers, let name = value["name"]?.string {
            let prefix = value.deleted ? "删除账本：" : (previous.isEmpty ? "Created ledger: " : "编辑账本：")
            log["details"] = .string(prefix + name)
        }
        try storage.save(dataset, .operationLogs, SourceRecord(id: logID, value: log))
    }

    /// Caller supplies device time for deterministic foreground and resume runs.
    @discardableResult
    public func catchUp(at now: Int64, zone: TimeZone = .current) throws -> Int {
        try runAutoRecords(at: now, zone: zone).added
    }

    /// Report cursor-only changes too. A matching transaction may already exist on this device.
    public func runAutoRecords(at now: Int64, zone: TimeZone = .current) throws -> AutoRecordRun {
        guard !transferring else { throw LedgerFailure.busy }
        let dataset = try activeID()
        return try storage.transaction {
            try Task.checkCancellation()
            let settings = try rawSettings(dataset)
            let account = AccountPreferences(settings)
            guard !account.needsSetup, (account.expiry ?? Int64.max) > now,
                var rules = settings["autoRecords"]?.array
            else { return AutoRecordRun() }
            var added = [LocalEdit]()
            var result = AutoRecordRun()
            let previousNotes = settings["categoryNotes"]?.object ?? [:]
            var notes = previousNotes
            for (index, item) in AutoRecordRule.indexed(rules) where item.enabled {
                try Task.checkCancellation()
                guard var rule = rules[index].object, item.createdAt > 0, rule.updated < Int64.max else {
                    continue
                }
                do {
                    try validateAutoRecord(
                        ledger: item.ledgerID, category: item.categoryID, type: item.type, dataset: dataset)
                } catch is AutoRecordIssue { continue }
                let due = try Schedule.occurrences(
                    item.schedule, ruleID: item.id, anchor: max(item.createdAt, item.lastRunAt), now: now,
                    zone: zone)
                guard let last = due.last else { continue }
                let label = item.type == "income" ? "收入" : "支出"
                let details = "Add \(label) \(NSDecimalNumber(decimal: item.amount).stringValue)"
                for entry in due {
                    try Task.checkCancellation()
                    // Includes tombstones. A user's deletion wins over catch-up.
                    if try !storage.records(dataset, .transactions, id: entry.id).isEmpty { continue }
                    let changes: Fields = [
                        "ledgerId": .string(item.ledgerID), "categoryId": .string(item.categoryID),
                        "amount": .number(item.amount), "date": .number(Decimal(entry.time)),
                        "note": .string(item.name), "type": .string(item.type),
                        "attachments": .array([]), "isDeleted": .bool(false),
                    ]
                    let edit = LocalEdit(.transactions, id: entry.id, changes: changes)
                    try persist(edit, dataset: dataset, now: now, logDetails: details)
                    added.append(edit)
                    if settings["categoryNotes"] == nil || settings["categoryNotes"]?.object != nil {
                        let previous = notes[item.categoryID]?.array ?? []
                        let note = LedgerValue.string(item.name)
                        notes[item.categoryID] = .array([note] + Array(previous.filter { $0 != note }.prefix(9)))
                    }
                }
                rule["lastRunAt"] = .number(Decimal(last.time))
                rule["updatedAt"] = .number(Decimal(max(now, rule.updated + 1)))
                rules[index] = .object(rule)
                result.advanced += 1
            }
            if result.advanced > 0 {
                try validateEdits(added, dataset: dataset)
                var changes: Fields = ["autoRecords": .array(rules)]
                if notes != previousNotes { changes["categoryNotes"] = .object(notes) }
                try persist(
                    LocalEdit(.settings, id: "main", changes: changes), dataset: dataset, now: now,
                    logOperation: false)
            }
            try Task.checkCancellation()
            result.added = added.count
            return result
        }
    }
}

enum Schedule {
    static func occurrences(_ rule: Fields, now: Int64, zone: TimeZone) throws -> [(id: String, time: Int64)] {
        let anchor = max(rule["createdAt"]?.millis ?? 0, rule["lastRunAt"]?.millis ?? 0)
        guard rule["enabled"]?.flag == true, anchor > 0, anchor < now else { return [] }
        let ruleID = try rule.required("id")
        guard let schedule = rule["schedule"]?.object, let kind = schedule["kind"]?.string,
            ["daily", "weekly", "monthly"].contains(kind)
        else { throw LedgerFailure.invalidRecord }
        return try occurrences(AutoRecordSchedule(schedule), ruleID: ruleID, anchor: anchor, now: now, zone: zone)
    }

    static func occurrences(
        _ schedule: AutoRecordSchedule, ruleID: String, anchor: Int64, now: Int64, zone: TimeZone
    ) throws -> [(id: String, time: Int64)] {
        guard anchor > 0, anchor < now else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = schedule.time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { throw AutoRecordIssue.time }
        let monthly = schedule.kind == .monthly
        let step: Calendar.Component = monthly ? .month : .day
        let start = Date(timeIntervalSince1970: Double(anchor) / 1000)
        guard var cursor = calendar.dateInterval(of: step, for: start)?.start else {
            throw LedgerFailure.invalidRecord
        }
        var output: [(id: String, time: Int64)] = []
        for _ in 0..<(366 * 8) {
            var d = calendar.dateComponents([.year, .month, .day], from: cursor)
            if monthly {
                guard let days = calendar.range(of: .day, in: .month, for: cursor) else {
                    throw LedgerFailure.invalidRecord
                }
                d.day = min(schedule.dayOfMonth, days.count)
            }
            d.hour = parts[0]
            d.minute = parts[1]
            guard let date = calendar.date(from: d), let next = calendar.date(byAdding: step, value: 1, to: cursor)
            else {
                throw LedgerFailure.invalidRecord
            }
            let timestamp = Int64((date.timeIntervalSince1970 * 1000).rounded())
            if timestamp > now { break }
            if timestamp > anchor
                && (schedule.kind != .weekly
                    || schedule.weekdays.contains(calendar.component(.weekday, from: date) - 1))
            {
                let suffix = String(format: "%04d%02d%02d", d.year ?? 0, d.month ?? 0, d.day ?? 0)
                output.append(("auto_\(ruleID)_\(suffix)", timestamp))
                if output.count == 366 { break }
            }
            cursor = next
        }
        return output
    }
}
