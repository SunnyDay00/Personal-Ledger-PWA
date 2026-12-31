import Foundation

public enum BackupAction: Sendable { case manual, restore, automatic }

extension LedgerDatabase {
    public func testBackup(_ form: DAVForm) async throws {
        try await DAVTransport(form, transfer: transfer).test()
    }

    /// Manual backup and restore both implement the original two-way merge.
    /// Do not treat a failed read as an empty remote directory.
    public func backup(_ action: BackupAction) async throws {
        try beginTransfer()
        defer { transferring = false }
        let identity = try syncIdentity()
        let dataset = identity.dataset
        let form = try backupForm()
        if action == .automatic && !form.automatic { return }
        let client = try DAVTransport(form, transfer: transfer)
        do {
            if action == .automatic && !identity.token.isEmpty {
                // Account and DAV availability are independent. Account failures are logged separately.
                try? await synchronize(identity, manual: false)
            }
            try checkIdentity(identity)
            guard try backupForm() == form else { throw LedgerFailure.sourceChanged }
            try await client.test()
            for attempt in 0...3 {
                do {
                    try checkIdentity(identity)
                    let original = try rawSettings(dataset)
                    guard DAVForm(original) == form else { throw LedgerFailure.sourceChanged }
                    let remote = try await client.download()
                    try checkIdentity(identity)
                    let files = try storage.transaction {
                        guard try rawSettings(dataset) == original else { throw LedgerFailure.sourceChanged }
                        try mergeBackup(remote, dataset: dataset)
                        return try backupFiles(dataset)
                    }
                    let merged = try backupForm()
                    for name in files.keys.sorted() {
                        try checkIdentity(identity)
                        guard try backupForm() == merged, let data = files[name] else {
                            throw LedgerFailure.sourceChanged
                        }
                        try await client.upload(data, name: name, prior: remote[name])
                    }
                    try checkIdentity(identity)
                    try storage.transaction {
                        var settings = try rawSettings(dataset)
                        guard DAVForm(settings) == merged else { throw LedgerFailure.sourceChanged }
                        if action != .restore {
                            let stamp = LedgerValue.number(Decimal(Self.timestamp))
                            settings["lastBackupTime"] = stamp
                            if action == .automatic { settings["lastAutoBackupTime"] = stamp }
                            try putSettings(settings, dataset: dataset)
                        }
                        try transferLog(
                            dataset, file: "Sync",
                            message: action == .automatic ? "Auto sync complete" : "Manual sync complete")
                        if action == .automatic {
                            try transferLog(dataset, file: "Auto Backup", message: "定期自动备份完成")
                        }
                    }
                    return
                } catch let failure as TransferFailure where failure.status == 412 && attempt < 3 {
                    continue
                }
            }
        } catch {
            if (try? syncIdentity()) == identity {
                try? transferLog(
                    dataset, file: action == .automatic ? "Auto Backup" : "Sync",
                    message: (error as? TransferFailure)?.message ?? "备份或恢复失败",
                    failure: true)
            }
            throw error
        }
    }

    func mergeBackup(_ remote: [String: LedgerResponse], dataset: String) throws {
        let decoder = JSONDecoder()
        func merge(_ table: LocalTable, _ records: [Fields], fallback: String = "default") throws {
            for record in records {
                var item = CloudFormat.local(record, table: table)
                let id = try item.required("id")
                if table != .ledgers && item.text("ledgerId").isEmpty { item["ledgerId"] = .string(fallback) }
                if let existing = try storage.records(dataset, table, id: id).first {
                    let old = CloudFormat.local(existing.value, table: table)
                    let previous =
                        old.updated == 0 && table == .transactions ? old["createdAt"]?.millis ?? 0 : old.updated
                    guard item.updated > previous else { continue }
                } else if item.updated == 0 {
                    item["updatedAt"] = .number(Decimal(Self.timestamp))
                }
                try storage.save(dataset, table, SourceRecord(id: id, value: item))
            }
        }
        if let file = remote["ledgers.json"] {
            try merge(.ledgers, decoder.decode([Fields].self, from: file.data))
        }
        if let file = remote["settings.json"] {
            let data = try decoder.decode(Fields.self, from: file.data)
            if let stats = data["cfConfig"], stats != .null {
                try storage.save(
                    dataset, .settings,
                    SourceRecord(
                        id: "cf_stats_config", value: ["key": .string("cf_stats_config"), "value": stats]))
            }
            if let value = data["settings"], value != .null {
                guard var settings = value.object else { throw LedgerFailure.invalidRecord }
                let current = try rawSettings(dataset)
                // A DAV snapshot must not replace the device session or advance
                // the D1 cursor past changes this device hasn't received.
                for key in [
                    "authSession", "authMode", "searchHistory", "lastSyncVersion", "isFirstRun", "lastBackupTime",
                    "lastAutoBackupTime",
                ] {
                    settings[key] = current[key]
                }
                if settings["categoryGroupVisibility"] == nil || settings["categoryGroupVisibility"] == .null {
                    settings["categoryGroupVisibility"] = current["categoryGroupVisibility"]
                }
                try reconcileAssistantConfiguration(&settings, current: current, dataset: dataset)
                try putSettings(settings, dataset: dataset)
            }
            let fallback = try rows(.ledgers).first?.text("id") ?? "default"
            for (table, key) in [(LocalTable.categories, "categories"), (.categoryGroups, "categoryGroups")] {
                guard let value = data[key] else { continue }
                guard let array = value.array else { throw LedgerFailure.invalidRecord }
                let records = array.compactMap(\.object)
                guard records.count == array.count else { throw LedgerFailure.invalidRecord }
                try merge(table, records, fallback: fallback)
            }
        }
        for name in remote.keys.sorted() where name.hasSuffix(".csv") {
            if let file = remote[name] { try merge(.transactions, BackupCSV.decode(file.data)) }
        }
    }

    func backupFiles(_ dataset: String) throws -> [String: Data] {
        func live(_ table: LocalTable) throws -> [Fields] {
            try rows(table).filter { !$0.deleted }.sorted {
                ($0["order"]?.number ?? 0) < ($1["order"]?.number ?? 0)
            }
        }
        let books = try live(.ledgers)
        let categories = try live(.categories)
        let groups = try live(.categoryGroups)
        let main = try rawSettings(dataset).filter {
            !["authMode", "authSession", "searchHistory"].contains($0.key)
        }
        var settings: Fields = [
            "settings": .object(main), "categories": .records(categories), "categoryGroups": .records(groups),
            "operationLogs": .array([]),
        ]
        settings["cfConfig"] = try storage.records(dataset, .settings, id: "cf_stats_config").first?.value["value"]
        var files = ["ledgers.json": try canonical(books), "settings.json": try canonical(settings)]
        let byBook = Dictionary(books.map { ($0.text("id"), $0) }, uniquingKeysWith: { a, _ in a })
        let byCategory = Dictionary(categories.map { ($0.text("id"), $0) }, uniquingKeysWith: { a, _ in a })
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let batches = try Dictionary(grouping: rows(.transactions)) { record -> String in
            let ledger = try record.required("ledgerId")
            guard let stamp = record["date"]?.millis else { throw LedgerFailure.invalidRecord }
            let year = calendar.component(.year, from: Date(timeIntervalSince1970: Double(stamp) / 1000))
            let name = "ledger_\(ledger)_\(year).csv"
            guard DAVTransport.allowed(name) else { throw LedgerFailure.invalidRecord }
            return name
        }
        for (name, batch) in batches {
            files[name] = try BackupCSV.encode(batch, categories: byCategory, books: byBook)
        }
        return files
    }
}
