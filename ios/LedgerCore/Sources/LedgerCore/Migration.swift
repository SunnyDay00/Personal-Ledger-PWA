import CryptoKit
import Foundation

public enum LedgerInstallation: Sendable {
    case active
    case confirmNew(UUID)
    case review(MigrationReport)
}

public struct MigrationReport: Sendable, Equatable {
    public let database: String
    public let version: Int
    public let counts: [String: Int]
    public let attachmentBytes: Int64
    public let remoteOnlyAttachments: Int
    public let otherDatabases: [String]
    fileprivate let receipt: UUID
}

/// A database instance is shared by the application, including all scenes.
/// Staging and activation never invoke the account or backup transport.
public actor LedgerDatabase {
    let storage: LocalStorage
    let transfer: LedgerTransfer
    var transferring = false
    var imageCacheGeneration = UUID()
    private var importing = false
    private var newInstallation: UUID?
    private var verified: (dataset: String, report: MigrationReport)?

    public init() throws {
        transfer = LedgerResponse.send
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true)
        storage = try LocalStorage(directory: support.appendingPathComponent("PersonalLedger", isDirectory: true))
    }

    init(directory: URL, testKey: SymmetricKey, transfer: @escaping LedgerTransfer = LedgerResponse.send) throws {
        self.transfer = transfer
        storage = try LocalStorage(directory: directory, testKey: testKey)
    }

    public func isActive() throws -> Bool {
        try storage.scalar("SELECT active FROM identity WHERE singleton=1") != nil
    }

    func activeID() throws -> String {
        let id = try currentDataset()
        if try storage.scalar(
            "SELECT 1 FROM records WHERE dataset=? AND collection='devicePreferences' AND record_id=?",
            [.text(id), .text(Self.sessionLock)]) != nil
        {
            throw LedgerFailure.reauthenticationRequired
        }
        return id
    }

    func currentDataset() throws -> String {
        guard let id = try storage.scalar("SELECT active FROM identity WHERE singleton=1") else {
            throw LedgerFailure.notActive
        }
        return id
    }

    public func inspectInstallation() async throws -> LedgerInstallation {
        if try isActive() { return .active }
        let reader = try await LegacyReader(resources: .module)
        try await reader.start()
        return try await inspectInstallation(from: reader)
    }

    public func hasStagedCopy() throws -> Bool {
        try storage.scalar("SELECT staging FROM identity WHERE singleton=1") != nil
    }

    private func inspectOrigin(_ reader: any LegacySource) async throws -> Inventory {
        guard !importing, try !isActive() else { throw LedgerFailure.busy }
        importing = true
        defer { importing = false }
        let inventory = try await reader.inventory()
        try Task.checkCancellation()
        return inventory
    }

    func inspectInstallation(from reader: any LegacySource) async throws -> LedgerInstallation {
        newInstallation = nil
        if try isActive() { return .active }
        let inventory = try await inspectOrigin(reader)
        if inventory.confirmsEmptyOrigin {
            guard verified == nil, try !hasStagedCopy(),
                try storage.scalar("SELECT record_id FROM records LIMIT 1") == nil
            else { throw LedgerFailure.incomplete }
            let receipt = UUID()
            newInstallation = receipt
            return .confirmNew(receipt)
        }
        _ = try inventory.select()
        return .review(try await stage(from: reader, expected: inventory))
    }

    public func confirmNewInstallation(_ receipt: UUID) async throws {
        guard receipt == newInstallation else { throw LedgerFailure.sourceChanged }
        let reader = try await LegacyReader(resources: .module)
        try await reader.start()
        try await confirmNewInstallation(receipt, from: reader)
    }

    func confirmNewInstallation(_ receipt: UUID, from reader: any LegacySource) async throws {
        guard receipt == newInstallation else { throw LedgerFailure.sourceChanged }
        newInstallation = nil
        let inventory = try await inspectOrigin(reader)
        guard inventory.confirmsEmptyOrigin else { throw LedgerFailure.sourceChanged }
        try prepareConfirmedNewInstallation()
    }

    /// Only the verified confirmation path and isolated tests may initialize a store.
    /// Never call this as a fallback for a failed, missing or ambiguous legacy read.
    func prepareConfirmedNewInstallation() throws {
        guard !importing, verified == nil, !transferring, let version = LedgerRelease.history.first?.version
        else { throw LedgerFailure.busy }
        try storage.transaction {
            try Task.checkCancellation()
            guard try !isActive(),
                try storage.scalar("SELECT staging FROM identity WHERE singleton=1") == nil,
                try storage.scalar("SELECT record_id FROM records LIMIT 1") == nil
            else { throw LedgerFailure.sourceChanged }
            let dataset = UUID().uuidString
            try putSettings(Self.initialSettings(version: version), dataset: dataset)
            try storage.run(
                "UPDATE identity SET active=? WHERE singleton=1 AND active IS NULL AND staging IS NULL",
                [.text(dataset)])
            guard try activeID() == dataset else { throw LedgerFailure.incomplete }
        }
    }

    public func stageLegacyUpgrade() async throws -> MigrationReport {
        guard !importing, try !isActive() else { throw LedgerFailure.busy }
        let reader = try await LegacyReader(resources: .module)
        try await reader.start()
        return try await stage(from: reader)
    }

    /// Every resumed run reads the source again and compares previously saved
    /// rows and parts. It cannot skip a changed prefix of an interrupted export.
    func stage(from reader: any LegacySource, expected: Inventory? = nil) async throws -> MigrationReport {
        guard !importing, try !isActive() else { throw LedgerFailure.busy }
        importing = true
        verified = nil
        newInstallation = nil
        defer { importing = false }
        let inventory = try await reader.inventory()
        if let expected, expected != inventory { throw LedgerFailure.sourceChanged }
        let source = try inventory.select()
        let dataset = try storage.transaction {
            if let previous = try storage.scalar("SELECT staging FROM identity WHERE singleton=1") {
                return previous
            }
            let id = UUID().uuidString
            try storage.run("UPDATE identity SET staging=? WHERE singleton=1 AND active IS NULL", [.text(id)])
            return id
        }
        let manifest = SourceRecord(
            id: "inventory",
            value: [
                "source": .string(source.name),
                "snapshot": try JSONDecoder().decode(LedgerValue.self, from: canonical(inventory)),
            ])
        try storage.transaction {
            try checkOrInsert(manifest, dataset, .preferences, verifyOnly: false)
            for (key, value) in inventory.preferences {
                try checkOrInsert(
                    SourceRecord(id: key, value: ["raw": .string(value)]), dataset,
                    .preferences, verifyOnly: false)
            }
        }
        var bytes: Int64 = 0
        // The second scan compares every record and every decrypted chunk. A
        // metadata-only recheck would miss same-sized replacements.
        for verify in [false, true] {
            bytes = 0
            for name in source.counts.keys.sorted() {
                guard let table = LocalTable(rawValue: name), table != .preferences,
                    let expected = source.counts[name], expected >= 0
                else {
                    throw LedgerFailure.unsupportedFormat
                }
                var seen = Set<String>()
                var last: String?
                while seen.count < expected {
                    try Task.checkCancellation()
                    let page = try await reader.page(source: source.name, table: name, after: last)
                    guard !page.isEmpty, page.count <= expected - seen.count else {
                        throw LedgerFailure.sourceChanged
                    }
                    try storage.transaction {
                        for record in page {
                            guard record.id == record.value[table.primaryKey]?.string,
                                seen.insert(record.id).inserted,
                                table.attachment == (record.bytes != nil)
                            else {
                                throw LedgerFailure.invalidRecord
                            }
                            try checkOrInsert(record, dataset, table, verifyOnly: verify)
                        }
                    }
                    for record in page {
                        guard let total = record.bytes else { continue }
                        guard total > 0 else { throw LedgerFailure.incomplete }
                        var offset = 0
                        while offset < total {
                            try Task.checkCancellation()
                            let part = try await reader.chunk(
                                source: source.name, table: name, id: record.id, offset: offset)
                            guard part.count == min(196608, total - offset) else { throw LedgerFailure.incomplete }
                            if let existing = try storage.part(dataset, table, record.id, offset: offset) {
                                guard existing == part else { throw LedgerFailure.sourceChanged }
                            } else {
                                guard !verify,
                                    try storage.part(dataset, table, record.id, offset: offset, storing: part)
                                        == part
                                else {
                                    throw LedgerFailure.incomplete
                                }
                            }
                            offset += part.count
                        }
                        bytes += Int64(total)
                    }
                    last = page.last?.id
                }
                guard
                    try storage.scalar(
                        "SELECT count(*) FROM records WHERE dataset=? AND collection=?",
                        [.text(dataset), .text(name)]) == String(expected)
                else {
                    throw LedgerFailure.incomplete
                }
            }
            guard try await reader.inventory() == inventory else { throw LedgerFailure.sourceChanged }
        }
        try Task.checkCancellation()
        guard try storage.records(dataset, .preferences, id: "inventory").first == manifest else {
            throw LedgerFailure.corrupt
        }
        let missing = try reconcile(dataset)
        let report = MigrationReport(
            database: source.name, version: source.version, counts: source.counts,
            attachmentBytes: bytes, remoteOnlyAttachments: missing,
            otherDatabases: inventory.sources.map(\.name).filter { $0 != source.name },
            receipt: UUID())
        verified = (dataset, report)
        return report
    }

    private func checkOrInsert(
        _ record: SourceRecord, _ dataset: String,
        _ table: LocalTable, verifyOnly: Bool
    ) throws {
        if let old = try storage.records(dataset, table, id: record.id).first {
            guard old == record else { throw LedgerFailure.sourceChanged }
        } else {
            guard !verifyOnly else { throw LedgerFailure.incomplete }
            try storage.save(dataset, table, record)
        }
    }

    func reconcile(_ dataset: String) throws -> Int {
        let ledgers = try storage.records(dataset, .ledgers)
        let ids = Set(ledgers.map(\.id))
        guard ledgers.contains(where: { !$0.value.deleted }) else { throw LedgerFailure.noConfirmedSource }
        let entries = try storage.records(dataset, .transactions).map {
            CloudFormat.local($0.value, table: .transactions)
        }
        var referenced = Set<String>()
        for value in entries where !value.deleted {
            if let keys = value["attachments"], keys != .null, keys.array == nil { throw LedgerFailure.corrupt }
            guard ids.contains(try value.required("ledgerId")), value["amount"]?.number != nil,
                value["date"]?.millis != nil
            else { throw LedgerFailure.invalidRecord }
            for key in value["attachments"]?.array ?? [] {
                guard let name = key.string, !name.isEmpty else { throw LedgerFailure.invalidRecord }
                referenced.insert(name)
            }
        }
        for ledger in ledgers where !ledger.value.deleted {
            let value = CloudFormat.local(ledger.value, table: .ledgers)
            if value["ledgerType"]?.string == "trading" {
                let stock = try LedgerMath.inventory(entries, ledgerID: ledger.id)
                guard stock.missing.isEmpty else { throw LedgerFailure.incompleteInventory }
            }
        }
        // Verify duplicate image keys across both storage roles without
        // assuming the display cache is complete.
        let cached = try storage.records(dataset, .images)
        let uploaded = try storage.records(dataset, .pendingUploads)
        let cachedSizes = Dictionary(uniqueKeysWithValues: cached.map { ($0.id, $0.bytes ?? 0) })
        for item in uploaded {
            if let size = cachedSizes[item.id] {
                guard size == item.bytes else { throw LedgerFailure.corrupt }
                for offset in stride(from: 0, to: size, by: 196608) {
                    let a = try storage.part(dataset, .images, item.id, offset: offset)
                    let b = try storage.part(dataset, .pendingUploads, item.id, offset: offset)
                    guard a != nil, a == b else { throw LedgerFailure.corrupt }
                }
            }
            referenced.remove(item.id)
        }
        referenced.subtract(cachedSizes.keys)
        return referenced.count
    }

    public func activate(_ report: MigrationReport) throws {
        guard !importing, let pending = verified, pending.report == report else {
            throw LedgerFailure.incomplete
        }
        try storage.transaction {
            // Apply the legacy category/group fallback only to the verified
            // native copy, without generating any sync tasks.
            let books = try storage.records(pending.dataset, .ledgers)
            guard let fallback = books.first(where: { !$0.value.deleted }) else { throw LedgerFailure.corrupt }
            // A verified live ledger takes precedence over a stale first-run marker.
            // Only the new native copy changes. Never enqueue a migration write.
            var settings = try rawSettings(pending.dataset)
            if settings["isFirstRun"]?.flag == true {
                settings["isFirstRun"] = .bool(false)
                try putSettings(settings, dataset: pending.dataset)
            }
            for table in [LocalTable.categories, .categoryGroups] {
                for row in try storage.records(pending.dataset, table) {
                    var value = CloudFormat.local(row.value, table: table)
                    guard (value["ledgerId"]?.string ?? "").isEmpty else { continue }
                    value["ledgerId"] = .string(fallback.id)
                    try storage.save(pending.dataset, table, SourceRecord(id: row.id, value: value))
                }
            }
            try storage.run(
                """
                UPDATE identity SET active=staging, staging=NULL
                WHERE singleton=1 AND staging=? AND active IS NULL
                """, [.text(pending.dataset)])
            guard try activeID() == pending.dataset else { throw LedgerFailure.incomplete }
        }
        verified = nil
    }

    /// Explicitly restart an unsuccessful import. This cannot delete a source
    /// database, the active dataset or any account data on a server.
    public func discardUnactivatedCopy() throws {
        guard !importing, try !isActive() else { throw LedgerFailure.busy }
        verified = nil
        try storage.transaction {
            try storage.run("DELETE FROM records WHERE dataset=(SELECT staging FROM identity WHERE singleton=1)")
            try storage.run("UPDATE identity SET staging=NULL WHERE singleton=1 AND active IS NULL")
        }
    }

    public func rows(_ table: LocalTable) throws -> [Fields] {
        let id = try activeID()
        return try storage.records(id, table).filter { table != .preferences || $0.id != "inventory" }.map {
            if table == .preferences { return ["key": .string($0.id), "value": $0.value["raw"] ?? .null] }
            return CloudFormat.local($0.value, table: table)
        }
    }

    /// Device history (including an explicit clear) takes precedence over
    /// legacy settings. A deleted AI key must not be restored from the old table.
    public func localSettings() throws -> Fields {
        let id = try activeID()
        var settings = try storage.records(id, .settings, id: "main").first?.value["value"]?.object ?? [:]
        if let debug = try storage.records(id, .preferences, id: "debugMode").first?.value["raw"]?.string {
            settings["debugMode"] = .bool(debug == "true")
        }
        if settings["aiConfig"] == nil, let old = try storage.records(id, .aiConfig, id: "main").first {
            settings["aiConfig"] = .object(old.value)
        }
        var history = settings["searchHistory"]?.array ?? []
        if let device = try storage.records(id, .preferences, id: "personal-ledger-search-history").first,
            let raw = device.value["raw"]?.string
        {
            history = (try? JSONDecoder().decode([LedgerValue].self, from: Data(raw.utf8))) ?? []
        }
        var seen = Set<String>()
        let terms = history.compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(10)
        settings["searchHistory"] = .array(terms.map { .string($0) })
        return settings
    }

    public func image(key: String) throws -> Data? {
        let id = try activeID()
        for table in [LocalTable.pendingUploads, .images] {
            guard let size = try storage.records(id, table, id: key).first?.bytes else { continue }
            var data = Data()
            while data.count < size {
                guard let part = try storage.part(id, table, key, offset: data.count),
                    part.count == min(196608, size - data.count)
                else { throw LedgerFailure.corrupt }
                data.append(part)
            }
            return data
        }
        return nil
    }
}
