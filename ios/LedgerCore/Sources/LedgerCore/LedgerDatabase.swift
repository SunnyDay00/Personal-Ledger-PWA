import CryptoKit
import Foundation

/// Shared by all scenes. Launch only opens the native store in Application Support.
public actor LedgerDatabase {
    let storage: LocalStorage
    let transfer: LedgerTransfer
    var transferring = false
    var imageCacheGeneration = UUID()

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

    /// An active store is always reused. Never turn an interrupted older
    /// installation or a read error into a new, empty account.
    public func openNativeStore() throws {
        try Task.checkCancellation()
        if try isActive() {
            let id = try currentDataset()
            guard !id.isEmpty,
                try storage.scalar(
                    "SELECT 1 FROM records WHERE dataset=? AND collection IN ('settings','ledgers') LIMIT 1",
                    [.text(id)]) != nil
            else { throw LedgerFailure.incomplete }
            return
        }
        guard !transferring, let version = LedgerRelease.history.first?.version else {
            throw LedgerFailure.unavailable
        }
        try storage.transaction {
            try Task.checkCancellation()
            guard try !isActive(),
                try storage.scalar("SELECT staging FROM identity WHERE singleton=1") == nil,
                try storage.scalar("SELECT record_id FROM records LIMIT 1") == nil
            else { throw LedgerFailure.incomplete }
            let dataset = UUID().uuidString
            try putSettings(Self.initialSettings(version: version), dataset: dataset)
            try storage.run(
                "UPDATE identity SET active=? WHERE singleton=1 AND active IS NULL AND staging IS NULL",
                [.text(dataset)])
            guard try activeID() == dataset else { throw LedgerFailure.incomplete }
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
