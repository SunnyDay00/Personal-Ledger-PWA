import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

/// Entirely synthetic endpoints. No URLSession, real keys or production container.
private actor SettingsServer {
    enum Mode { case account, unavailable, malformed, dav }
    let mode: Mode
    private(set) var calls: [String] = []
    private(set) var uploads: [String: Data] = [:]
    private(set) var attempts = 0
    private weak var db: LedgerDatabase?
    init(_ mode: Mode) { self.mode = mode }
    func editDuringNextUpload(_ database: LedgerDatabase) { db = database }

    func receive(_ request: URLRequest) async throws -> LedgerResponse {
        let url = try #require(request.url)
        let method = request.httpMethod ?? ""
        let key = method + " " + url.path
        calls.append(key)
        func reply(_ text: String, status: Int = 200, etag: String? = nil) -> LedgerResponse {
            LedgerResponse(status: status, data: Data(text.utf8), etag: etag)
        }
        if url.host == "dav.invalid" {
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
            if method == "PROPFIND" {
                if request.value(forHTTPHeaderField: "Depth") == "0" { return reply("", status: 207) }
                return reply(
                    """
                    <D:multistatus xmlns:D="DAV:">
                    <D:response><D:href>/data/ledgers.json</D:href></D:response>
                    <D:response><D:href>/data/ledger_life.csv</D:href></D:response>
                    <D:response><D:href>https://other.invalid/data/unrelated.txt</D:href></D:response>
                    </D:multistatus>
                    """, status: 207)
            }
            if method == "GET", url.lastPathComponent == "ledgers.json" {
                return reply("[]", etag: "\"v\(attempts)\"")
            }
            if method == "GET", url.lastPathComponent == "ledger_life.csv" {
                return reply(
                    mode == .malformed
                        ? "not a backup"
                        : """
                        id,ledgerId,amount,type,categoryId,date,note,createdAt,updatedAt
                        restored,life,12.34,expense,food,1791691200000,测试,1791691200000,1791691200001
                        """)
            }
            if method == "PUT" {
                if url.lastPathComponent == "ledgers.json" {
                    #expect(request.value(forHTTPHeaderField: "If-Match") == "\"v\(attempts)\"")
                    attempts += 1
                    if attempts == 1 { return reply("", status: 412) }
                } else {
                    #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
                }
                uploads[url.lastPathComponent] = request.httpBody
                return reply("", status: 201)
            }
        } else {
            #expect(url.host == "sync.sssr.edu.kg")
            if key == "POST /auth/login" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                return reply(
                    #"{"user":{"id":"u","username":"demo"},"token":"test-only","expiresAt":4102444800000,"logoutAfter":"permanent"}"#
                )
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only")
            if key == "GET /sync/version" { return reply(#"{"version":5}"#) }
            if key == "GET /sync/pull" {
                if mode == .unavailable { return reply("", status: 503) }
                return reply(
                    #"{"version":5,"ledgers":[],"transactions":[],"categories":[],"groups":[],"settings":{"updated_at":1,"data":{"themeMode":"light"}}}"#
                )
            }
            if key == "POST /sync/push" {
                let raw = try #require(request.httpBody)
                let data = try JSONDecoder().decode(Fields.self, from: raw)
                let revision = try #require(data["settings"]?.object?["updated_at"]?.millis)
                #expect(!String(decoding: raw, as: UTF8.self).contains("test-only"))
                if let db {
                    self.db = nil
                    var next = SyncTiming()
                    next.delay = 17
                    try await db.saveSyncTiming(next)
                }
                return reply(
                    """
                    {"ok":true,"version":5,"accepted":[{"entityType":"settings","id":"main","updatedAt":\(revision)}]}
                    """)
            }
            if key == "POST /auth/logout" { return reply("{}") }
        }
        throw LedgerFailure.invalidRecord
    }
}

@MainActor private func withAccount(
    _ mode: SettingsServer.Mode,
    _ body: @MainActor (LedgerDatabase, SettingsServer) async throws -> Void
) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let server = SettingsServer(mode)
    let database = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256), transfer: { try await server.receive($0) })
    let report = try await database.stage(from: HomeReviewSource())
    try await database.activate(report)
    let requests = await server.calls
    #expect(requests.isEmpty)
    try await body(database, server)
}

private func fakeLogin() -> LoginForm {
    var form = LoginForm()
    form.username = "demo"
    form.password = "sample-only"
    return form
}

@Test @MainActor func failedFirstPullNeverSeedsAccount() async throws {
    try await withAccount(.unavailable) { db, server in
        let before = try await db.rows(.transactions)
        do {
            try await db.signIn(fakeLogin())
            Issue.record("接受了失败的全量拉取")
        } catch let error as TransferFailure { #expect(error.status == 503) }
        let calls = await server.calls
        #expect(calls == ["POST /auth/login", "GET /sync/pull"])
        let after = try await db.rows(.transactions)
        let account = try await db.accountPreferences()
        #expect(account.username == nil)
        #expect(before == after)
    }
}

@Test @MainActor func acknowledgmentLeavesLaterDeviceEditQueued() async throws {
    try await withAccount(.account) { db, server in
        try await db.signIn(fakeLogin())
        try await db.saveSyncTiming(SyncTiming())
        await server.editDuringNextUpload(db)
        try await db.syncAccount(manual: true)
        let remaining = try await db.rows(.syncQueue)
        let preferences = try await db.accountPreferences()
        #expect(remaining.count == 1)
        #expect(preferences.timing.delay == 17)
        try await db.syncAccount(manual: true)
        let confirmed = try await db.rows(.syncQueue)
        #expect(confirmed.isEmpty)
        try await db.logoutAndReset()
        let fresh = try await db.accountPreferences()
        #expect(fresh.needsSetup && fresh.username == nil)
        for table in [
            LocalTable.syncQueue, .ledgers, .transactions, .images, .backupLogs, .operationLogs, .aiMessages,
        ] {
            let rows = try await db.rows(table)
            #expect(rows.isEmpty)
        }
        let calls = await server.calls
        #expect(calls.last == "POST /auth/logout")
    }
}

private func fakeDAV() -> DAVForm {
    var form = DAVForm()
    form.url = "https://dav.invalid/data/"
    form.user = "user"
    form.password = "sample-only"
    return form
}
@Test @MainActor func restoreBothReadsLegacyFileAndWritesChangedYear() async throws {
    try await withAccount(.dav) { db, server in
        try await db.saveBackupForm(fakeDAV(), replacing: DAVForm())
        try await db.backup(.restore)
        let files = await server.uploads
        let attempts = await server.attempts
        #expect(attempts == 2)
        #expect(files["ledger_life.csv"] == nil)
        let csv = try #require(files["ledger_life_2026.csv"])
        let restored = try BackupCSV.decode(csv).filter { $0["id"] == .string("restored") }
        #expect(restored.count == 1)
        let raw = try #require(files["settings.json"])
        let envelope = try JSONDecoder().decode(Fields.self, from: raw)
        let settings = try #require(envelope["settings"]?.object)
        for key in ["authMode", "authSession", "searchHistory"] { #expect(settings[key] == nil) }
        let preferences = try await db.accountPreferences()
        #expect(preferences.lastBackup == nil)
    }
}

@Test @MainActor func malformedDAVAbortsBeforeWrite() async throws {
    try await withAccount(.malformed) { db, server in
        try await db.saveBackupForm(fakeDAV(), replacing: DAVForm())
        let before = try await db.rows(.transactions)
        do {
            try await db.backup(.manual)
            Issue.record("接受了损坏的备份")
        } catch let error as LedgerFailure { #expect(error == .invalidRecord) }
        let after = try await db.rows(.transactions)
        let files = await server.uploads
        let logs = try await db.syncLogs()
        #expect(files.isEmpty && before == after)
        #expect(logs.first?["status"] == .string("failure"))
        #expect(!String(decoding: try canonical(logs), as: UTF8.self).contains("sample-only"))
    }
}
@Test func backupFormatRoundTrip() throws {
    let row: Fields = [
        "id": .string("t"), "ledgerId": .string("life"), "amount": .number(Decimal(235) / 100),
        "type": .string("expense"), "note": .string("咖啡, \"双份\"\r\n第二行"), "date": .number(1_791_691_200_000),
        "attachments": .array([.string("a,b"), .string("c\"d")]), "tradeKeys": .array([.string("a,b")]),
        "originalAmount": .number(0), "isDeleted": .bool(true),
    ]
    let data = try BackupCSV.encode([row], categories: [:], books: ["life": ["name": .string("个人,账本")]])
    #expect(Array(data.prefix(3)) == [0xef, 0xbb, 0xbf])
    let decoded = try BackupCSV.decode(data)
    #expect(decoded.count == 1)
    for (field, value) in row { #expect(decoded.first?[field] == value) }
}

@Test func backupTimingAndLegacySession() {
    var values = fakeDAV().values
    values["backupAutoEnabled"] = .bool(true)
    values["authMode"] = .string("authenticated")
    values["authSession"] = .object(["token": .string("sample"), "expiresAt": .number(123)])
    let first = AccountPreferences(values)
    #expect(first.expiry == nil && !first.policyKnown)
    var schedule = BackupSchedule()
    let now = Date(ms: 1_791_691_200_000)
    let reminder = schedule.update(first, now: now)
    #expect(!reminder && schedule.due == now.addingTimeInterval(300))
    values["lastBackupTime"] = .number(Decimal(now.ms - 8 * 86_400_000))
    let prefs = AccountPreferences(values)
    let shouldNotify = schedule.update(prefs, now: now)
    let again = schedule.update(prefs, now: now)
    #expect(shouldNotify && !again && schedule.due == now.addingTimeInterval(60))
}

// Keep the server version, local edit timestamp and returned row visibility
// independent. The worker may expose its next version before all batches land.
private actor AccountReplica {
    enum Mode { case delayed, rollback, conflict, batches, invalidSession }
    let mode: Mode
    var pulls = [Int64]()
    var sizes = [Int]()
    var version: Int64 = 600_000
    var stored: [String: Fields] = [:]
    var missing = true
    var user = "u"

    init(_ mode: Mode) { self.mode = mode }
    func allowPull() { missing = false }
    func loginAs(_ id: String) { user = id }

    func receive(_ request: URLRequest) throws -> LedgerResponse {
        let url = try #require(request.url)
        #expect(url.host == "sync.sssr.edu.kg")
        func response(_ fields: Fields, status: Int = 200) throws -> LedgerResponse {
            LedgerResponse(status: status, data: try JSONEncoder().encode(fields))
        }
        if url.path == "/auth/login" {
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return try response([
                "user": .object(["id": .string(user), "username": .string("demo")]),
                "token": .string("test-account-only"), "logoutAfter": .string("permanent"),
                "expiresAt": .number(4_102_444_800_000),
            ])
        }
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-account-only")
        switch url.path {
        case "/auth/me":
            return try response([:], status: 401)
        case "/auth/logout":
            return try response([:])
        case "/sync/version":
            return try response(["version": .number(Decimal(mode == .rollback ? 500_000 : version))])
        case "/sync/pull":
            let since = try #require(Int64(String((url.query ?? "").dropFirst(6))))
            pulls.append(since)
            if mode == .delayed, pulls.count > 1, since < version {
                stored["delayed"] = [
                    "name": .string("另一台设备"), "id": .string("delayed"),
                    "updated_at": .number(33), "server_updated_at": .number(600_000),
                ]
            }
            let rows = stored.values.filter {
                ($0["server_updated_at"]?.millis ?? 0) > since && !(mode == .conflict && missing)
            }
            return try response([
                "version": .number(Decimal(version)), "ledgers": .records(Array(rows)),
                "transactions": .array([]), "categories": .array([]), "groups": .array([]),
                "settings": .object(["updated_at": .number(1), "data": .object([:])]),
            ])
        case "/sync/push":
            let payload = try JSONDecoder().decode(Fields.self, from: #require(request.httpBody))
            let batch = payload.list("ledgers")
            sizes.append(batch.count)
            if mode == .batches && sizes.count == 2 { return try response([:], status: 503) }
            version += 1
            var accepted = [Fields]()
            var conflicts = [Fields]()
            for var row in batch {
                let id = row.text("id")
                let revision = try #require(row["updated_at"]?.millis)
                var receipt: Fields = [
                    "id": .string(id), "entityType": .string("ledger"), "updatedAt": .number(Decimal(revision)),
                ]
                if mode == .conflict {
                    row["name"] = .string("云端同时间版本")
                    row["server_updated_at"] = .number(100)
                    stored[id] = row
                }
                if let previous = stored[id] {
                    receipt["remoteUpdatedAt"] = previous["updated_at"]
                    receipt["serverUpdatedAt"] = previous["server_updated_at"]
                    conflicts.append(receipt)
                } else {
                    receipt["serverUpdatedAt"] = .number(Decimal(version))
                    accepted.append(receipt)
                    row["server_updated_at"] = .number(Decimal(version))
                    stored[id] = row
                }
            }
            return try response([
                "ok": .bool(true), "version": .number(Decimal(version)),
                "accepted": .records(accepted), "superseded": .records(conflicts),
            ])
        default: throw LedgerFailure.invalidRecord
        }
    }
}

extension LedgerDatabase {
    fileprivate func forceVerificationDue() throws {
        let value: Fields = [
            "version": .number(Decimal(try accountPreferences().version)), "due": .number(1),
        ]
        try storage.save(activeID(), .preferences, SourceRecord(id: SyncVerification.key, value: value))
    }

    fileprivate func expireForTest() throws {
        let dataset = try activeID()
        var settings = try rawSettings(dataset)
        var session = try #require(settings.sessionFields)
        session["logoutAfter"] = .string("week")
        session["expiresAt"] = .number(1)
        settings["authSession"] = .object(session)
        try putSettings(settings, dataset: dataset)
    }
}

@MainActor private func replica(_ mode: AccountReplica.Mode, pendingImage: Bool = false) async throws
    -> (LedgerDatabase, AccountReplica)
{
    let server = AccountReplica(mode)
    let db = try LedgerDatabase(
        directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
        testKey: SymmetricKey(size: .bits256), transfer: { try await server.receive($0) })
    let report = try await db.stage(from: HomeReviewSource(pendingIcon: pendingImage))
    try await db.activate(report)
    try await db.signIn(fakeLogin())
    return (db, server)
}

@Test @MainActor func lateRowIsRecoveredEvenWithTheSamePublishedVersion() async throws {
    let (db, server) = try await replica(.delayed)
    try await db.forceVerificationDue()
    let pulled = try await db.syncAccount(manual: false, checkVersion: true)
    let books = try await db.rows(.ledgers)
    #expect(pulled && books.contains { $0.text("id") == "delayed" })
    let unchanged = try await db.syncAccount(manual: false, checkVersion: true)
    let cursors = await server.pulls
    #expect(!unchanged && cursors == [0, 480_000])
}

@Test @MainActor func regressedCloudVersionDoesNotReportSuccess() async throws {
    let (db, server) = try await replica(.rollback)
    try await db.apply([LocalEdit(.ledgers, id: "life", changes: ["name": .string("新名称")])], at: 999)
    do {
        try await db.syncAccount(manual: false, checkVersion: true)
        Issue.record("云端版本倒退不应被视为同步完成")
    } catch is TransferFailure {}
    do {
        try await db.syncAccount(manual: true)
        Issue.record("手动同步不应向版本倒退的账号推送数据")
    } catch is TransferFailure {}
    let queue = try await db.rows(.syncQueue)
    let writes = await server.sizes
    #expect(queue.count == 1 && writes.isEmpty)
}

@Test @MainActor func supersededNeedsVisibleWinnerBeforeRemovingQueuedEdit() async throws {
    let (db, server) = try await replica(.conflict)
    try await db.apply([LocalEdit(.ledgers, id: "life", changes: ["name": .string("手机")])], at: 999)
    do {
        try await db.syncAccount(manual: true)
        Issue.record("未拉到云端记录时清除了队列")
    } catch is TransferFailure {}
    let pending = try await db.rows(.syncQueue)
    let before = try await db.accountPreferences()
    #expect(pending.count == 1 && before.version == 600_000)
    await server.allowPull()
    try await db.syncAccount(manual: true)
    let after = try await db.rows(.ledgers)
    let empty = try await db.rows(.syncQueue).isEmpty
    let cursors = await server.pulls
    #expect(cursors == [0, 99, 99])
    #expect(empty && after.contains { $0.text("name") == "云端同时间版本" })
}

@Test @MainActor func aFailedBatchIsRetriedWithoutDuplicatingOrLosingRecords() async throws {
    let (db, server) = try await replica(.batches)
    let edits = (0..<85).map { LocalEdit(.ledgers, id: "test-\($0)", changes: ["name": .string("本\($0)")]) }
    try await db.apply(edits, at: 700)
    do {
        try await db.syncAccount(manual: true)
        Issue.record("忽略了中途服务不可用")
    } catch let e as TransferFailure { #expect(e.status == 503) }
    let prior = try await db.rows(.syncQueue)
    #expect(prior.count == 85)
    try await db.syncAccount(manual: true)
    let sizes = await server.sizes
    let saved = await server.stored.count
    let remaining = try await db.rows(.syncQueue)
    #expect(sizes == [40, 40, 40, 40, 5])
    #expect(saved == 85 && remaining.isEmpty)
}

@Test @MainActor func invalidSessionProtectsPendingEditsAndOnlyOwnerCanUnlock() async throws {
    let (db, server) = try await replica(.invalidSession)
    try await db.apply([LocalEdit(.ledgers, id: "life", changes: ["name": .string("离线账本")])], at: 999)
    do {
        try await db.validateSession(online: true)
        Issue.record("失效会话未锁定")
    } catch LedgerFailure.reauthenticationRequired {}
    let home = LedgerHomeModel(database: db)
    await home.refresh()
    #expect(home.reauthenticationRequired && home.book == nil && !home.canOpenShortcut)
    await server.loginAs("another")
    do {
        try await home.resumePendingAccount(fakeLogin())
        Issue.record("其他账号不应解锁")
    } catch is TransferFailure {}
    do {
        _ = try await db.rows(.ledgers)
        Issue.record("未解锁时不应读取账本")
    } catch LedgerFailure.reauthenticationRequired {}
    let prior = await server.sizes
    #expect(prior.isEmpty)
    await server.loginAs("u")
    try await home.resumePendingAccount(fakeLogin())
    #expect(!home.reauthenticationRequired && home.input?.queued == 1)
    try await db.syncAccount(manual: false)
    let saved = await server.stored["life"]?.text("name")
    #expect(saved == "离线账本")
}

@Test @MainActor func offlineExpiryProtectsEvenAPendingImageWithoutAnEdit() async throws {
    let (db, _) = try await replica(.invalidSession, pendingImage: true)
    try await db.expireForTest()
    let home = LedgerHomeModel(database: db)
    await home.refresh()
    #expect(home.reauthenticationRequired && home.timeline == nil)
    try await home.resumePendingAccount(fakeLogin())
    let bytes = try await db.image(key: "review-icon")
    #expect(bytes?.isEmpty == false)
}

@Test @MainActor func expiryStillExitsIfEverythingWasSent() async throws {
    let (db, _) = try await replica(.invalidSession)
    try await db.expireForTest()
    try await db.validateSession(online: false)
    let prefs = try await db.accountPreferences()
    #expect(prefs.needsSetup && prefs.username == nil)
}

@Test func transientSyncFailuresBackOffAndRespectRateLimiting() {
    let now = Date()
    var retry = SyncRetry()
    for seconds in [3, 6, 12, 24, 48, 60, 60] {
        retry.failed(status: 503, now: now)
        #expect(!retry.ready(at: now.addingTimeInterval(Double(seconds - 1))))
        #expect(retry.ready(at: now.addingTimeInterval(Double(seconds))))
    }
    retry = SyncRetry()
    retry.failed(status: 429, now: now)
    #expect(!retry.ready(at: now.addingTimeInterval(59)))
}
