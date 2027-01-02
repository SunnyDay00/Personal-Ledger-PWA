import Foundation

// The worker reserves its version before applying any of the row batches.
// Treat an observed version as provisional until a later overlapping read.
// Only persist bookkeeping on this device, never in the shared settings.
struct SyncVerification {
    static let key = "native-sync-verification"
    let since: Int64
    let due: Int64

    init(version: Int64, stored: Fields?, now: Int64) {
        // The worker's sequence uses milliseconds. Include the boundary itself
        // because /sync/pull uses a strict greater-than comparison.
        if version == 0 {
            due = 0
        } else if stored?["version"]?.millis == version {
            due = min(stored?["due"]?.millis ?? 0, now + 10_000)
        } else {
            // The first probe after an upgrade checks the most recent window.
            due = now
        }
        let safe = max(0, version)
        since = due == 0 ? safe : max(0, safe - 120_000)
    }

    func needsCheck(at now: Int64) -> Bool { due > 0 && now >= due }
}

extension LedgerDatabase {
    func verification(_ dataset: String, version: Int64) throws -> SyncVerification {
        let state = try storage.records(dataset, .preferences, id: SyncVerification.key).first?.value
        return SyncVerification(version: version, stored: state, now: Self.timestamp)
    }

    func notePull(_ dataset: String, from old: Int64, to version: Int64) throws {
        let previous = try verification(dataset, version: old)
        let now = Self.timestamp
        let due: Int64
        if version != old {
            due = now + 8_000
        } else if previous.needsCheck(at: now) {
            due = 0
        } else {
            due = previous.due
        }
        let value: Fields = ["version": .number(Decimal(version)), "due": .number(Decimal(due))]
        try storage.save(dataset, .preferences, SourceRecord(id: SyncVerification.key, value: value))
    }
}

// A superseded response only says that the server declined our write. It
// cannot retire the pending edit until we have read the authoritative value.
struct SyncReceipts {
    typealias Receipt = CloudFormat.Receipt
    private(set) var accepted = Set<Receipt>()
    private var conflicts = [Receipt: Int64]()
    private(set) var since: Int64
    private(set) var minimumVersion: Int64

    init(since: Int64, version: Int64) {
        self.since = since
        minimumVersion = version
    }

    mutating func add(_ response: Fields, sent: [Fields]) throws {
        guard response["ok"]?.flag == true || response["success"]?.flag == true else {
            throw LedgerFailure.invalidRecord
        }
        minimumVersion = max(minimumVersion, response["version"]?.millis ?? 0)
        let expected = Set(
            sent.map {
                Receipt(kind: $0.text("entityType"), id: $0.text("entityId"), revision: $0.updated)
            })
        CloudFormat.forEachReceipt(response) { receipt, superseded, data in
            guard expected.contains(receipt) else { return }
            let server = max(0, data["serverUpdatedAt"]?.millis ?? 0)
            minimumVersion = max(minimumVersion, server)
            if superseded {
                since = min(since, max(0, server - 1))
                conflicts[receipt] = max(receipt.revision, data["remoteUpdatedAt"]?.millis ?? 0)
            } else {
                accepted.insert(receipt)
            }
        }
    }

    func verifiedConflicts(in pull: CloudPull) throws -> Set<Receipt> {
        guard pull.version >= minimumVersion else {
            throw TransferFailure("云端版本暂时落后，已保留本机数据，将重新核对")
        }
        guard !conflicts.isEmpty else { return [] }
        var visible = [String: Int64]()
        for (table, _) in CloudPull.tables {
            guard let kind = table.entity else { continue }
            for row in pull.items[table] ?? [] {
                visible[kind + ":" + row.text("id")] = row.updated
            }
        }
        if let settings = pull.settings {
            visible["settings:main"] = settings["updated_at"]?.millis ?? settings.updated
        }
        for (entry, minimum) in conflicts {
            guard let revision = visible[entry.kind + ":" + entry.id], revision >= minimum else {
                throw TransferFailure("尚未拉到云端更新的记录，已保留本机待同步项")
            }
        }
        return Set(conflicts.keys)
    }
}
