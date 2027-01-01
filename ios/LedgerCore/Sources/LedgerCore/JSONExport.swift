import Foundation

public enum JSONExportMode: Equatable, Sendable { case standard, complete }

/// Data owned by the running app, in addition to the active database snapshot.
public struct JSONExportContext: Sendable {
    let scope: SettingsScope
    let ledgerID: String
    let order: [String]
    let date: Int64
    let period: LedgerMath.Period
    let online: Bool
    let syncing: Bool
    let lastError: String?

    public init(
        scope: SettingsScope, ledgerID: String, order: [String], date: Int64, period: LedgerMath.Period,
        online: Bool, syncing: Bool, lastError: String?
    ) {
        self.scope = scope
        self.ledgerID = ledgerID
        self.order = order
        self.date = date
        self.period = period
        self.online = online
        self.syncing = syncing
        self.lastError = lastError
    }
}

extension LedgerDatabase {
    /// Mirrors exportToJson(state), not the database file, sync payload or WebDAV archive.
    /// Credentials are opt-in on each individual export. Filtering is performed
    /// before encoding so no unfiltered temporary file exists in standard mode.
    public func exportJSON(
        _ context: JSONExportContext, mode: JSONExportMode = .standard, at time: Int64, zone: TimeZone = .current
    ) throws -> LedgerExport {
        try Task.checkCancellation()
        guard try settingsScope() == context.scope, let latest = LedgerRelease.history.first else {
            throw LedgerFailure.sourceChanged
        }
        let settings = try localSettings()
        let account = AccountPreferences(settings)
        guard !account.needsSetup, account.expiry.map({ $0 > time }) ?? true else {
            throw LedgerFailure.sourceChanged
        }
        let stamp = LedgerValue.number(Decimal(time))
        let positions = Dictionary(
            context.order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let books = try rows(.ledgers).filter { !$0.deleted }.sorted {
            (positions[$0.text("id")] ?? Int.max) < (positions[$1.text("id")] ?? Int.max)
        }.map { source in
            var row = source
            row["isDeleted"] = .bool(false)
            row["ledgerType"] = .string(source.tradeBook ? "trading" : "accounting")
            row["displayCurrency"] = row["displayCurrency"] ?? .string("CNY")
            row["themeColor"] = row["themeColor"] ?? .string("#007AFF")
            row["createdAt"] = row["createdAt"] ?? stamp
            row["updatedAt"] = row["updatedAt"] ?? stamp
            return row
        }
        guard books.contains(where: { $0.text("id") == context.ledgerID }) else {
            throw LedgerFailure.sourceChanged
        }
        func ordered(_ table: LocalTable) throws -> [Fields] {
            try rows(table).filter { !$0.deleted }.sorted {
                ($0["order"]?.number ?? 0) < ($1["order"]?.number ?? 0)
            }
        }
        let categories = try ordered(.categories).map { source in
            var row = source
            row["isDeleted"] = .bool(false)
            row["isCustom"] = .bool(source["isCustom"]?.flag == true)
            row["updatedAt"] = row["updatedAt"] ?? stamp
            row["icon"] = row["icon"] ?? .string("Circle")
            row["order"] = row["order"] ?? .number(0)
            row["tradeItemType"] = .string(
                ["cardKey", "card_key"].contains(source.text("tradeItemType")) ? "cardKey" : "normal")
            for key in ["buyCurrency", "sellCurrency"] { row[key] = row[key] ?? .string("CNY") }
            for key in ["buyFeeRate", "sellFeeRate"] { row[key] = row[key] ?? .number(0) }
            return row
        }
        let catalog = Dictionary(
            categories.map { ($0.text("id"), $0.text("ledgerId")) }, uniquingKeysWith: { a, _ in a })
        var claimed = Set<String>()
        let groups = try ordered(.categoryGroups).map { source in
            var row = source
            let ledger = source.text("ledgerId")
            guard !ledger.isEmpty else { return row }
            let members = (source["categoryIds"]?.array ?? []).compactMap(\.string)
                .filter { catalog[$0] == ledger && claimed.insert($0).inserted }
            row["categoryIds"] = .strings(members)
            return row
        }
        func descending(_ a: Fields, _ b: Fields, _ key: String) -> Bool {
            let left = a[key]?.millis ?? 0
            let right = b[key]?.millis ?? 0
            return left == right ? b.text("id").utf16.lexicographicallyPrecedes(a.text("id").utf16) : left > right
        }
        try Task.checkCancellation()
        let transactions = try rows(.transactions).filter { !$0.deleted }.sorted { descending($0, $1, "date") }.map
        { source in
            var row = source
            row["isDeleted"] = .bool(false)
            row["currencyCode"] = row["currencyCode"] ?? .string("CNY")
            row["note"] = row["note"] ?? .string("")
            row["attachments"] = .array(source["attachments"]?.array ?? [])
            row["createdAt"] = row["createdAt"] ?? row["date"] ?? stamp
            row["updatedAt"] = row["updatedAt"] ?? row["date"] ?? stamp
            return row
        }
        let operations = try rows(.operationLogs).sorted { descending($0, $1, "timestamp") }
        let backups = try rows(.backupLogs).sorted { descending($0, $1, "timestamp") }
        let queued = try rows(.syncQueue).count
        let status = context.syncing ? "syncing" : (context.lastError == nil ? "idle" : "error")
        var state: Fields = [
            "ledgers": .records(books), "transactions": .records(transactions),
            "categories": .records(categories), "categoryGroups": .records(groups),
            "settings": .object(Self.exportSettings(settings, version: latest.version, mode: mode)),
            "currentLedgerId": .string(context.ledgerID), "currentDate": .number(Decimal(context.date)),
            "timeRange": .string(context.period.rawValue), "operationLogs": .records(operations),
            "backupLogs": .records(
                mode == .complete
                    ? backups
                    : backups.map { log in
                        log.filter { ["id", "timestamp", "type", "action", "status"].contains($0.key) }
                    }), "updateLogs": .records(LedgerRelease.history.map(\.fields)),
            "syncStatus": .string(status), "isOnline": .bool(context.online), "pendingSyncCount": .count(queued),
        ]
        if mode == .complete, let error = context.lastError { state["lastSyncError"] = .string(error) }
        let saved = try storage.records(activeID(), .preferences, id: "personal-ledger-exchange-rates:CNY").first
        if let raw = saved?.value["raw"]?.string,
            let rates = try? JSONDecoder().decode(Fields.self, from: Data(raw.utf8)),
            rates["rates"]?.object?["CNY"]?.number == 1
        {
            let keys: Set<String> = [
                "baseCode", "provider", "fetchedAt", "rates", "timeLastUpdateUnix", "timeNextUpdateUnix",
            ]
            state["exchangeRates"] = .object(mode == .complete ? rates : rates.filter { keys.contains($0.key) })
        } else {
            state["exchangeRates"] = .object([
                "baseCode": .string("CNY"), "provider": .string("local"), "fetchedAt": stamp,
                "rates": .object(["CNY": .number(1)]),
            ])
        }
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        let bytes = try encoder.encode(state)
        try Task.checkCancellation()
        return LedgerExport(
            filename: LedgerExport.filename("ledger_backup", at: time, zone: zone, suffix: "json"),
            data: bytes, count: transactions.count)
    }

    /// Defaults shared by a new installation and the 7.7.1 JSON projection.
    static func initialSettings(version: String) -> Fields {
        [
            "themeMode": .string("auto"), "customThemeColor": .string("#007AFF"), "enableAnimations": .bool(false),
            "enableSound": .bool(true), "enableHaptics": .bool(true), "hapticStrength": .number(2),
            "fontContrast": .string("normal"), "webdavUrl": .string(""), "webdavUser": .string(""),
            "webdavPass": .string(""), "enableCloudSync": .bool(false), "backupReminderDays": .number(7),
            "backupAutoEnabled": .bool(false), "backupIntervalDays": .number(7), "syncDebounceSeconds": .number(3),
            "versionCheckIntervalFg": .number(10), "versionCheckIntervalBg": .number(20),
            "budget": .object(LedgerBudget(nil).fields), "keypadHeight": .number(40), "categoryRows": .number(5),
            "categoryGroupVisibility": .object([:]), "categoryNotes": .object([:]), "searchHistory": .array([]),
            "lastSyncVersion": .number(0), "settingsUpdatedAt": .number(0), "lastAutoBackupTime": .number(0),
            "exportStartDate": .string(""), "exportEndDate": .string(""), "isFirstRun": .bool(true),
            "authMode": .string("guest"),
            "version": .string(version), "debugMode": .bool(false), "defaultLedgerId": .string(""),
            "homeQuickActions": .array([]), "autoRecords": .array([]),
        ]
    }

    static func exportSettings(_ saved: Fields, version: String, mode: JSONExportMode) -> Fields {
        var values = initialSettings(version: version)
        values["isFirstRun"] = .bool(false)
        let extra: Set<String> = ["imageCacheLimit", "lastBackupTime"]
        let privateKeys: Set<String> = [
            "webdavUrl", "webdavUser", "webdavPass", "enableCloudSync",
            "backupAutoEnabled", "lastSyncVersion",
        ]
        // Unknown configuration extensions can contain credentials. Standard
        // exports use only the known non-sensitive settings and AI metadata.
        if mode == .complete {
            values.merge(saved) { _, stored in stored }
            values["authMode"] = .string(saved.sessionFields == nil ? "guest" : "authenticated")
            values["authSession"] = saved.sessionFields.map(LedgerValue.object)
        } else {
            for (key, value) in saved
            where !privateKeys.contains(key) && (values[key] != nil || extra.contains(key)) {
                values[key] = value
            }
            for key in ["webdavUrl", "webdavUser", "webdavPass"] { values.removeValue(forKey: key) }
            values["authMode"] = .string("guest")
        }
        var ai = saved["aiConfig"]?.object ?? [:]
        if mode == .standard {
            ai = ai.filter { ["model", "updatedAt"].contains($0.key) }
        }
        ai["id"] = .string("main")
        ai["provider"] = .string("deepseek")
        ai["model"] = ai["model"] ?? .string(AssistantChoice.flash.rawValue)
        if mode == .complete { ai["apiKey"] = ai["apiKey"] ?? .string("") }
        ai["updatedAt"] = ai["updatedAt"] ?? .number(0)
        values["aiConfig"] = .object(ai)
        return values
    }
}
