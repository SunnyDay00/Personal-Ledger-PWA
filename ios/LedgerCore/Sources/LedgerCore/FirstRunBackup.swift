import Foundation

/// Only presence flags are exposed to the consent UI. No auth session is retained,
/// and the selected file is decoded once so a changed file cannot bypass review.
public struct FirstRunBackup: Sendable, Identifiable, CustomStringConvertible, CustomDebugStringConvertible {
    public let id = UUID()
    public var hasWebDAV: Bool { !webDAV.isEmpty }
    public var hasAIKey: Bool { !aiKey.isEmpty }
    public var description: String { "FirstRunBackup" }
    public var debugDescription: String { description }

    fileprivate let scope: SettingsScope
    fileprivate let current: String
    fileprivate let tables: [LocalTable: [Fields]]
    fileprivate let settings: Fields
    fileprivate let webDAV: Fields
    fileprivate let aiKey: String
}

extension LedgerDatabase {
    // Restore only known preferences. Credentials are reviewed separately.
    private static func restoredPreferences(_ source: Fields, version: String) -> Fields {
        var settings = initialSettings(version: version)
        let excluded: Set<String> = [
            "webdavUrl", "webdavUser", "webdavPass", "enableCloudSync", "backupAutoEnabled",
            "lastSyncVersion", "settingsUpdatedAt", "lastAutoBackupTime", "isFirstRun", "searchHistory",
            "authMode", "version",
        ]
        for (key, value) in source
        where !excluded.contains(key) && (settings[key] != nil || key == "imageCacheLimit") {
            settings[key] = value
        }
        settings["aiConfig"] = .object([
            "id": .string("main"), "provider": .string("deepseek"),
            "model": source["aiConfig"]?.object?["model"] ?? .string(AssistantChoice.flash.rawValue),
        ])
        return settings
    }

    public func prepareFirstRunBackup(_ bytes: Data, matching scope: SettingsScope) throws -> FirstRunBackup {
        try requireFirstRun(scope)
        guard let version = LedgerRelease.history.first?.version else { throw LedgerFailure.corrupt }
        let payload = try JSONDecoder().decode(Fields.self, from: bytes)
        if let settings = payload["settings"], settings.object == nil { throw LedgerFailure.invalidRecord }
        let source = payload["settings"]?.object ?? [:]
        var settings = Self.restoredPreferences(source, version: version)
        // Device choices, auth credentials, sync revisions and automatic uploads never
        // come from a file. There is no login or external request on this path.
        let device = try localSettings()
        settings["searchHistory"] = device["searchHistory"] ?? .array([])
        settings["backupAutoEnabled"] = .bool(false)
        settings["enableCloudSync"] = .bool(false)
        settings["lastBackupTime"] = nil
        settings["lastAutoBackupTime"] = .number(0)
        settings["lastSyncVersion"] = .number(0)
        settings["authMode"] = .string("guest")
        settings["authSession"] = nil
        settings["cfConfig"] = nil
        settings["isFirstRun"] = .bool(true)
        let davKeys = ["webdavUrl", "webdavUser", "webdavPass"]
        let webDAV = source.filter { davKeys.contains($0.key) && !($0.value.string ?? "").isEmpty }
        let aiKey = (source["aiConfig"]?.object?.text("apiKey") ?? "").trimmingCharacters(
            in: .whitespacesAndNewlines)

        var tables: [LocalTable: [Fields]] = [:]
        var selected = payload.text("currentLedgerId")
        var bookIDs = Set<String>()
        let included: [LocalTable] = [
            .ledgers, .categories, .categoryGroups, .transactions, .operationLogs, .backupLogs,
        ]
        for table in included {
            let field = payload[table.rawValue] ?? .array([])
            guard let values = field.array else { throw LedgerFailure.invalidRecord }
            var ids = Set<String>()
            var records: [Fields] = []
            for value in values {
                try Task.checkCancellation()
                guard let raw = value.object else { throw LedgerFailure.invalidRecord }
                var row = CloudFormat.local(raw, table: table)
                let id = try row.required("id")
                guard !id.utf8.contains(0), ids.insert(id).inserted else { throw LedgerFailure.invalidRecord }
                if row.deleted { continue }
                switch table {
                case .ledgers:
                    guard !row.text("name").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw LedgerFailure.invalidRecord
                    }
                    row["ledgerType"] = .string(row.tradeBook ? "trading" : "accounting")
                    row["themeColor"] = row["themeColor"] ?? .string("#007AFF")
                    row["displayCurrency"] = row["displayCurrency"] ?? .string("CNY")
                    bookIDs.insert(id)
                case .categories, .categoryGroups:
                    if row.text("ledgerId").isEmpty { row["ledgerId"] = .string(selected) }
                    if table == .categoryGroups, let members = row["categoryIds"], members.array == nil {
                        throw LedgerFailure.invalidRecord
                    }
                case .transactions:
                    if row.text("ledgerId").isEmpty, bookIDs.count == 1 { row["ledgerId"] = .string(selected) }
                    guard bookIDs.contains(row.text("ledgerId")), row["amount"]?.number != nil,
                        row["date"]?.millis != nil, ["income", "expense"].contains(row.text("type"))
                    else { throw LedgerFailure.invalidRecord }
                    for key in ["tradeAllocations", "tradeKeys", "tradeKeyAllocations", "attachments"] {
                        if let list = row[key], list != .null, list.array == nil {
                            throw LedgerFailure.invalidRecord
                        }
                    }
                case .operationLogs, .backupLogs:
                    guard row["timestamp"]?.millis != nil else { throw LedgerFailure.invalidRecord }
                default: throw LedgerFailure.invalidRecord
                }
                records.append(row)
            }
            if table == .ledgers {
                guard let first = records.first else { throw LedgerFailure.invalidRecord }
                if !bookIDs.contains(selected) { selected = try first.required("id") }
            }
            tables[table] = records
        }
        return FirstRunBackup(
            scope: scope, current: selected, tables: tables, settings: settings,
            webDAV: webDAV, aiKey: aiKey)
    }

    /// No data is written before optional credentials have been reviewed.
    public func restoreFirstRunBackup(
        _ backup: FirstRunBackup, includeWebDAV: Bool = false, includeAIKey: Bool = false, at time: Int64
    ) throws {
        guard !transferring else { throw LedgerFailure.busy }
        try storage.transaction {
            try requireFirstRun(backup.scope)
            let dataset = try activeID()
            let now = LedgerValue.number(Decimal(time))
            var settings = backup.settings
            settings["settingsUpdatedAt"] = now
            if includeWebDAV { settings.merge(backup.webDAV) { _, selected in selected } }
            var ai = settings["aiConfig"]?.object ?? [:]
            ai["apiKey"] = .string(includeAIKey ? backup.aiKey : "")
            ai["dataConsentAt"] = nil
            ai["updatedAt"] = includeAIKey && backup.hasAIKey ? now : .number(0)
            settings["aiConfig"] = .object(ai)
            try storage.save(dataset, .aiConfig, SourceRecord(id: "main", value: ai))
            try putSettings(settings, dataset: dataset)
            for (table, records) in backup.tables {
                for var row in records {
                    try Task.checkCancellation()
                    if table.entity != nil {
                        row["isDeleted"] = .bool(false)
                        row["updatedAt"] = now
                        if table == .ledgers || table == .transactions {
                            row["createdAt"] = row["createdAt"] ?? row["date"] ?? now
                        }
                    }
                    try storage.save(dataset, table, SourceRecord(id: try row.required("id"), value: row))
                }
            }
            _ = try reconcile(dataset)
            try remember(.ledger(backup.current))
            try queueInitialUpload(dataset)
            try completeFirstRun(dataset)
        }
    }
}
