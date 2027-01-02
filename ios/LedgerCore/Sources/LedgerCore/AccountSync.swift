import Foundation

struct CloudPull: Sendable {
    static let tables: [(LocalTable, String)] = [
        (.ledgers, "ledgers"), (.categories, "categories"), (.categoryGroups, "groups"),
        (.transactions, "transactions"),
    ]
    var items: [LocalTable: [Fields]] = [:]
    let version: Int64
    var settings: Fields?
    var count: Int { items.values.reduce(settings == nil ? 0 : 1) { $0 + $1.count } }
    var isEmpty: Bool { count == 0 }

    init(_ data: Fields) throws {
        guard let stamp = data["version"]?.millis, stamp >= 0, data["settings"] != nil else {
            throw LedgerFailure.invalidRecord
        }
        version = stamp
        for (table, key) in Self.tables {
            if table == .categoryGroups && data[key] == nil { continue }
            guard let list = data[key]?.array else { throw LedgerFailure.invalidRecord }
            items[table] = try list.map { value in
                guard let source = value.object else { throw LedgerFailure.invalidRecord }
                var row = CloudFormat.local(source, table: table)
                row["user_id"] = nil
                row["server_updated_at"] = nil
                _ = try row.required("id")
                guard row["updatedAt"]?.millis != nil else { throw LedgerFailure.invalidRecord }
                for key in ["categoryIds", "attachments", "tradeKeys", "tradeKeyAllocations", "tradeAllocations"] {
                    if row[key] == .string("null") { row[key] = .null }
                    if let v = row[key], v != .null, v.array == nil { throw LedgerFailure.invalidRecord }
                }
                if table == .transactions && !row.deleted {
                    guard row["amount"]?.number != nil, row["date"]?.millis != nil else {
                        throw LedgerFailure.invalidRecord
                    }
                }
                return row
            }
        }
        if data["settings"] != .null {
            guard let values = data["settings"]?.object else { throw LedgerFailure.invalidRecord }
            settings = values
        }
    }
}

extension LedgerDatabase {
    func hasLocalEntities(_ dataset: String) throws -> Bool {
        try storage.scalar(
            "SELECT record_id FROM records WHERE dataset=? AND collection IN ('ledgers','categories','categoryGroups','transactions') LIMIT 1",
            [.text(dataset)]) != nil
    }

    func mergeCloud(
        _ pull: CloudPull, dataset: String, conflicts: Set<CloudFormat.Receipt> = [],
        protected: Set<String> = []
    ) throws {
        var settings = try rawSettings(dataset)
        let prior = settings["lastSyncVersion"]?.millis ?? 0
        guard try pull.version >= prior || !hasLocalEntities(dataset) else {
            throw LedgerFailure.sourceChanged
        }
        for (table, _) in CloudPull.tables {
            for value in pull.items[table] ?? [] {
                let id = try value.required("id")
                guard let kind = table.entity, !protected.contains(kind + ":" + id) else { continue }
                let old = try storage.records(dataset, table, id: id).first.map {
                    CloudFormat.local($0.value, table: table)
                }
                // An equal-revision write rejected by D1 must converge to its
                // actual stored value. Never resurrect a tombstone on a tie.
                let tie =
                    old?.updated == value.updated && old?.deleted == value.deleted
                    && conflicts.contains(.init(kind: kind, id: id, revision: value.updated))
                guard tie || CloudFormat.shouldApply(value, over: old) else { continue }
                try storage.save(dataset, table, SourceRecord(id: id, value: value))
            }
        }
        if let remote = pull.settings, !protected.contains("settings:main") {
            let revision = remote["updated_at"]?.millis ?? remote.updated
            if revision >= (settings["settingsUpdatedAt"]?.millis ?? 0) {
                var changes: Fields
                if let json = remote["data"]?.string {
                    changes = try JSONDecoder().decode(Fields.self, from: Data(json.utf8))
                } else {
                    changes = remote["data"]?.object ?? remote
                }
                let disabled = settings["backupReminderDays"]?.millis == 0
                if changes["aiConfig"] != nil {
                    try reconcileAssistantConfiguration(&changes, current: settings, dataset: dataset)
                }
                for key in CloudFormat.settingsKeys {
                    if let field = changes[key] { settings[key] = field }
                }
                if disabled { settings["backupReminderDays"] = .number(0) }
                settings["settingsUpdatedAt"] = .number(Decimal(revision))
            }
        }
        settings["lastSyncVersion"] = .number(Decimal(pull.version))
        try putSettings(settings, dataset: dataset)
        try notePull(dataset, from: prior, to: pull.version)
    }

    func queueInitialUpload(_ dataset: String) throws {
        let now = Self.timestamp
        func enqueue(_ type: String, _ id: String, _ revision: Int64, _ deleted: Bool) throws {
            let key = type + ":" + id
            let record: Fields = [
                "id": .string(key), "entityId": .string(id), "entityType": .string(type),
                "operation": .string(deleted ? "delete" : "upsert"), "createdAt": .number(Decimal(now)),
                "updatedAt": .number(Decimal(revision)),
            ]
            try storage.save(dataset, .syncQueue, SourceRecord(id: key, value: record))
        }
        for (table, _) in CloudPull.tables {
            guard let type = table.entity else { throw LedgerFailure.invalidRecord }
            for row in try rows(table) {
                let stamp = row["updatedAt"]?.millis ?? row["createdAt"]?.millis ?? row["date"]?.millis ?? now
                try enqueue(type, try row.required("id"), stamp, row.deleted)
                if table == .transactions {
                    for key in row["attachments"]?.array?.compactMap(\.string) ?? [] {
                        guard try storage.records(dataset, .pendingUploads, id: key).isEmpty,
                            let source = try storage.records(dataset, .images, id: key).first,
                            let bytes = try image(key: key), !bytes.isEmpty
                        else { continue }
                        let copy = SourceRecord(
                            id: key, value: ["key": .string(key), "createdAt": .number(Decimal(now))],
                            bytes: bytes.count, mime: source.mime)
                        try storage.save(dataset, .pendingUploads, copy)
                        for start in stride(from: 0, to: bytes.count, by: 196608) {
                            let chunk = bytes.subdata(in: start..<min(start + 196608, bytes.count))
                            _ = try storage.part(dataset, .pendingUploads, key, offset: start, storing: chunk)
                        }
                    }
                }
            }
        }
        try enqueue("settings", "main", now, false)
    }

    func pushSnapshot(_ queue: inout [Fields], dataset: String, fallback: String) throws -> Fields {
        var payload: Fields = [:]
        for (table, name) in CloudPull.tables {
            let selected = queue.indices.filter { queue[$0]["entityType"]?.string == table.entity }
            guard !selected.isEmpty else { continue }
            let values = try selected.map { index -> Fields in
                let item = queue[index]
                let id = try item.required("entityId")
                let record = try storage.records(dataset, table, id: id).first?.value
                guard record != nil || item.text("operation") == "delete" else {
                    throw LedgerFailure.sourceChanged
                }
                var local = CloudFormat.local(record ?? [:], table: table)
                if record == nil {
                    local = [
                        "id": .string(id), "name": .string(""), "isDeleted": .bool(true),
                        "themeColor": .string("#007AFF"),
                        "amount": .number(0), "type": .string("expense"), "categoryId": .string(""),
                        "icon": .string("Circle"),
                        "date": .number(Decimal(item.updated)),
                    ]
                }
                if table != .ledgers && local.text("ledgerId").isEmpty { local["ledgerId"] = .string(fallback) }
                let revision = max(local.updated, item.updated)
                queue[index]["updatedAt"] = .number(Decimal(revision))
                return try CloudFormat.wire(local, table: table, revision: revision)
            }
            payload[name] = .records(values)
        }
        if let index = queue.firstIndex(where: { $0.text("entityType") == "settings" }) {
            let values = try rawSettings(dataset)
            let revision = max(queue[index].updated, values["settingsUpdatedAt"]?.millis ?? 0)
            queue[index]["updatedAt"] = .number(Decimal(revision))
            let row: Fields = ["key": .string("main"), "value": .object(values)]
            payload["settings"] = .object(
                try CloudFormat.wire(
                    row, table: .settings, revision: revision))
        }
        return payload
    }

    private func uploadPending(_ identity: SyncIdentity, keys: Set<String>) async throws {
        let dataset = identity.dataset
        for key in keys.sorted() {
            try checkIdentity(identity)
            guard let item = try storage.records(dataset, .pendingUploads, id: key).first else { continue }
            guard let bytes = try image(key: item.id), !bytes.isEmpty else { throw LedgerFailure.corrupt }
            let mime =
                item.mime?.hasPrefix("image/") == true
                    && item.mime?.rangeOfCharacter(from: .controlCharacters) == nil ? item.mime : nil
            let reply = try await accountRequest(
                "/upload/image", identity: identity, timeout: 20,
                image: (item.id, bytes, mime ?? "application/octet-stream"))
            guard reply.text("key") == item.id else { throw LedgerFailure.invalidRecord }
            try storage.transaction {
                guard try storage.records(dataset, .pendingUploads, id: item.id).first == item,
                    try image(key: item.id) == bytes
                else { return }
                // A pending-only image can be the sole local copy after migration.
                if try storage.records(dataset, .images, id: item.id).isEmpty {
                    let copy = SourceRecord(
                        id: item.id,
                        value: [
                            "key": .string(item.id), "size": .count(bytes.count),
                            "lastAccess": .number(Decimal(Self.timestamp)),
                        ], bytes: bytes.count, mime: mime)
                    try storage.save(dataset, .images, copy)
                    for start in stride(from: 0, to: bytes.count, by: 196608) {
                        _ = try storage.part(
                            dataset, .images, item.id, offset: start,
                            storing: bytes.subdata(in: start..<min(start + 196608, bytes.count)))
                    }
                }
                try storage.run(
                    "DELETE FROM records WHERE dataset=? AND collection='pending_uploads' AND record_id=?",
                    [.text(dataset), .text(item.id)])
            }
        }
    }

    public func testAccount() async throws -> Int64 {
        let identity = try syncIdentity()
        guard !identity.token.isEmpty else { throw TransferFailure("请先登录账号") }
        let response = try await accountRequest("/sync/version", identity: identity, timeout: 25)
        guard let version = response["version"]?.millis, version >= 0 else { throw LedgerFailure.invalidRecord }
        return version
    }

    @discardableResult public func syncAccount(manual: Bool, checkVersion: Bool = false) async throws -> Bool {
        try beginTransfer()
        defer { transferring = false }
        let identity = try syncIdentity()
        guard !identity.token.isEmpty else { throw TransferFailure("请先登录账号") }
        let version = checkVersion ? try await testAccount() : nil
        try checkIdentity(identity)
        if let version {
            let local = try accountPreferences().version
            let populated = try hasLocalEntities(identity.dataset)
            if populated && version < local {
                throw TransferFailure("云端版本暂时落后，已保留本机数据，将重新核对")
            }
            if populated, version == local,
                try !verification(identity.dataset, version: local).needsCheck(at: Self.timestamp),
                try storage.scalar(
                    "SELECT 1 FROM records WHERE dataset=? AND collection='syncQueue' LIMIT 1",
                    [.text(identity.dataset)]) == nil
            {
                return false
            }
        }
        try await synchronize(identity, manual: manual, observedVersion: version)
        return true
    }

    // Keep related tables in dependency order. Use one immutable snapshot and
    // acknowledge only after a successful pull, including when a later batch fails.
    static let uploadBatchLimit = 40
    func synchronize(
        _ identity: SyncIdentity, manual: Bool, initial: Bool = false,
        observedVersion: Int64? = nil
    ) async throws {
        let dataset = identity.dataset
        do {
            let oldVersion = try accountPreferences().version
            let populated = try hasLocalEntities(dataset)
            let check = try verification(dataset, version: oldVersion)
            let since: Int64 = initial || !populated ? 0 : check.since
            let pending = try rows(.syncQueue)
            let order = CloudPull.tables.compactMap { $0.0.entity } + ["settings"]
            let byKind = Dictionary(grouping: pending) { $0.text("entityType") }
            let queue = order.flatMap { byKind[$0] ?? [] }
            guard queue.count == pending.count else { throw LedgerFailure.invalidRecord }
            var original = [String: Fields]()
            for item in queue {
                guard original.updateValue(item, forKey: try item.required("id")) == nil else {
                    throw LedgerFailure.invalidRecord
                }
            }
            var sent: [Fields] = []
            var baseline = observedVersion ?? 0
            if !queue.isEmpty && observedVersion == nil && populated && oldVersion > 0 {
                // Refuse to seed a regressed account, even on a manual upload.
                baseline = try await testAccount()
                try checkIdentity(identity)
                guard baseline >= oldVersion else {
                    throw TransferFailure("云端版本暂时落后，已暂停上传并保留本机数据")
                }
            }
            var report = SyncReceipts(since: since, version: max(baseline, populated ? oldVersion : 0))
            if !queue.isEmpty {
                let fallback = try rows(.ledgers).first(where: { !$0.deleted })?.text("id") ?? "default"
                for index in stride(from: 0, to: queue.count, by: Self.uploadBatchLimit) {
                    try checkIdentity(identity)
                    let end = min(index + Self.uploadBatchLimit, queue.count)
                    // A later batch may have changed while an earlier request was in flight.
                    // Defer those edits to the next run instead of sending stale content.
                    var batch = try queue[index..<end].filter { item in
                        try storage.records(dataset, .syncQueue, id: item.text("id")).first?.value == item
                    }
                    if batch.isEmpty { continue }
                    let payload = try pushSnapshot(&batch, dataset: dataset, fallback: fallback)
                    let keys = Set(
                        payload.list("transactions").flatMap {
                            $0["attachments"]?.array?.compactMap(\.string) ?? []
                        })
                    try await uploadPending(identity, keys: keys)
                    let response = try await accountRequest("/sync/push", identity: identity, body: payload)
                    try report.add(response, sent: batch)
                    sent.append(contentsOf: batch)
                }
            }
            let result = try await accountRequest(
                "/sync/pull?since=\(report.since)", identity: identity, timeout: 45)
            let pull = try CloudPull(result)
            try checkIdentity(identity)
            let conflicts = try report.verifiedConflicts(in: pull)
            let receipts = report.accepted.union(conflicts)
            let acknowledged = sent.indices.filter { CloudFormat.confirmed(sent[$0], by: receipts) }
            let cleared = Set(acknowledged.map { sent[$0].text("id") })
            try storage.transaction {
                let protected = Set(
                    try rows(.syncQueue).compactMap { item -> String? in
                        let id = item.text("id")
                        guard original[id] != item || !cleared.contains(id) else { return nil }
                        return item.text("entityType") + ":" + item.text("entityId")
                    })
                try mergeCloud(pull, dataset: dataset, conflicts: conflicts, protected: protected)
                for index in acknowledged {
                    guard let item = original[sent[index].text("id")] else { throw LedgerFailure.sourceChanged }
                    let id = try item.required("id")
                    guard try storage.records(dataset, .syncQueue, id: id).first?.value == item else { continue }
                    try storage.run(
                        "DELETE FROM records WHERE dataset=? AND collection='syncQueue' AND record_id=?",
                        [.text(dataset), .text(id)])
                }
                guard acknowledged.count == sent.count else { return }
                let title = initial ? "账号接管全量同步成功" : manual ? "手动增量同步成功" : "增量同步成功"
                try transferLog(
                    dataset, file: "D1 Sync",
                    message: "\(title)：确认 \(acknowledged.count) 项，云端优先 \(conflicts.count) 项，核对 \(pull.count) 项",
                    full: initial)
            }
            if acknowledged.count != sent.count { throw TransferFailure("部分记录未收到确认，已保留待同步项") }
        } catch {
            if (try? syncIdentity()) == identity {
                try? transferLog(
                    dataset, file: "D1 Sync", message: (error as? TransferFailure)?.message ?? "同步失败",
                    failure: true, full: initial)
            }
            throw error
        }
    }
}
