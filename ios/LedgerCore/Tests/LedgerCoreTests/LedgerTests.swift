import CryptoKit
import Foundation
import Testing

@testable import LedgerCore

@MainActor private final class Fixture: LegacySource {
    var bytes = Data([11, 22, 33])
    var interrupted = false
    var reads = 0
    let records: [String: [SourceRecord]] = [
        "ledgers": [SourceRecord(id: "l", value: ["id": .string("l"), "name": .string("示例")])],
        "categories": [
            SourceRecord(
                id: "c", value: ["id": .string("c"), "ledgerId": .string("l"), "type": .string("expense")])
        ],
        "transactions": [
            SourceRecord(
                id: "t",
                value: [
                    "id": .string("t"), "amount": .number(30),
                    "type": .string("expense"), "date": .number(10), "categoryId": .string("c"),
                    "ledgerId": .string("l"),
                    "attachments": .array([.string("pending"), .string("remote")]),
                ])
        ],
        "pending_uploads": [
            SourceRecord(id: "pending", value: ["key": .string("pending")], bytes: 3, mime: "image/png")
        ],
        "syncQueue": [
            SourceRecord(
                id: "transaction:t",
                value: [
                    "id": .string("transaction:t"),
                    "entityId": .string("t"), "entityType": .string("transaction"), "updatedAt": .number(30),
                ])
        ],
    ]
    func inventory() async throws -> Inventory {
        Inventory(
            sources: [.init(name: "FinanceDB_v9", version: 50, counts: records.mapValues(\.count))],
            preferences: ["personal-ledger-search-history": "[]"])
    }
    func page(source: String, table: String, after: String?) async throws -> [SourceRecord] {
        after == nil ? records[table] ?? [] : []
    }
    func chunk(source: String, table: String, id: String, offset: Int) async throws -> Data {
        reads += 1
        if interrupted { throw LedgerFailure.unavailable }
        return bytes
    }
}

@Test @MainActor func interruptionAndActivation() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = SymmetricKey(size: .bits256)
    let db = try LedgerDatabase(directory: folder, testKey: key)
    let fixture = Fixture()
    fixture.interrupted = true
    do {
        _ = try await db.stage(from: fixture)
        Issue.record("Unexpected success")
    } catch LedgerFailure.unavailable {}
    let active = try await db.isActive()
    #expect(!active)
    fixture.interrupted = false
    let report = try await db.stage(from: fixture)
    #expect(report.remoteOnlyAttachments == 1)
    #expect(report.attachmentBytes == 3)
    try await db.activate(report)
    let reopened = try LedgerDatabase(directory: folder, testKey: key)
    let original = try await reopened.image(key: "pending")
    #expect(original == fixture.bytes)
    let pending = try await reopened.rows(.syncQueue)
    #expect(pending.count == 1)
    let before = fixture.reads
    do {
        _ = try await reopened.stage(from: fixture)
        Issue.record("Repeated migration")
    } catch LedgerFailure.busy {}
    #expect(fixture.reads == before)
    do {
        try await reopened.apply(
            [
                LocalEdit(.transactions, id: "t", changes: ["amount": .number(40)]),
                LocalEdit(.transactions, id: "invalid", changes: [:]),
            ], at: 41)
        Issue.record("Expected a rollback")
    } catch LedgerFailure.invalidRecord {}
    let restored = try await reopened.rows(.transactions)
    #expect(restored.first?["amount"] == .number(30))
    try await reopened.apply([LocalEdit(.transactions, id: "t", changes: ["amount": .number(42)])], at: 42)
    let queue = try await reopened.rows(.syncQueue)
    #expect(queue.count == 1)
    #expect(queue.first?["updatedAt"] == .number(42))
}

@Test func apiShape() throws {
    let settings: Fields = [
        "key": .string("main"),
        "value": .object([
            "themeMode": .string("auto"), "authSession": .object(["token": .string("fixture")]),
            "searchHistory": .array([]), "cfConfig": .object([:]), "unrecognised": .bool(true),
        ]),
    ]
    let wire = try CloudFormat.wire(settings, table: .settings, revision: 7)
    #expect(wire["data"] == .object(["themeMode": .string("auto")]))
    let group: Fields = ["id": .string("g"), "ledger_id": .string("l"), "category_ids": .string("[\"c\"]")]
    let encoded = try CloudFormat.wire(group, table: .categoryGroups, revision: 8)
    #expect(encoded["category_ids"] == .array([.string("c")]))
    #expect(encoded["ledger_id"] == .string("l"))
    #expect(
        CloudFormat.shouldApply(
            ["updatedAt": .number(10), "isDeleted": .bool(true)],
            over: ["updatedAt": .number(10)]))
    let reply: Fields = [
        "results": .object([
            "superseded": .array([
                .object([
                    "entityType": .string("groups"), "id": .string("g"), "updatedAt": .number(9),
                ])
            ])
        ])
    ]
    var queue: Fields = [
        "entityType": .string("categoryGroup"), "entityId": .string("g"), "updatedAt": .number(10),
    ]
    #expect(!CloudFormat.confirmed(queue, by: reply))
    queue["updatedAt"] = .number(9)
    #expect(CloudFormat.confirmed(queue, by: reply))
}

@Test func previousPeriodAndSpecificBatch() throws {
    let buy = try LedgerMath.quote(price: 100, quantity: 2, cnyRate: 1, feePercent: 1, buying: true)
    let sell = try LedgerMath.quote(price: 130, quantity: 1, cnyRate: 1, feePercent: 2, buying: false)
    #expect(buy.amount == 202)
    #expect(sell.amount == Decimal(12740) / 100)
    let rows: [Fields] = [
        [
            "id": .string("b"), "ledgerId": .string("l"), "categoryId": .string("c"), "date": .number(1),
            "type": .string("expense"), "amount": .number(buy.amount), "tradeQuantity": .number(2),
            "tradeFeeRate": .number(1), "tradeGrossAmount": .number(buy.gross),
        ],
        [
            "id": .string("s"), "ledgerId": .string("l"), "categoryId": .string("c"), "date": .number(2),
            "type": .string("income"), "amount": .number(sell.amount), "tradeQuantity": .number(1),
            "tradeAllocations": .array([.object(["buyTransactionId": .string("b"), "quantity": .number(1)])]),
        ],
    ]
    let inventory = try LedgerMath.inventory(rows, ledgerID: "l", from: 2)
    #expect(inventory.profit == Decimal(2640) / 100)
    #expect(inventory.lots["c"]?.first?.remaining == 1)
    let summary = try LedgerMath.summary(rows, ledgerID: "l", period: 1..<3)
    #expect(summary.balance == Decimal(-7460) / 100)
}

@Test func monthlyCatchupRestoresMonthEnd() throws {
    let rule: Fields = [
        "id": .string("r"), "createdAt": .number(1_706_745_600_000), "enabled": .bool(true),
        "schedule": .object(["kind": .string("monthly"), "dayOfMonth": .number(31), "time": .string("08:00")]),
    ]
    let utc = try #require(TimeZone(secondsFromGMT: 0))
    let occurrences = try Schedule.occurrences(rule, now: 1_711_929_600_000, zone: utc)
    #expect(occurrences.map(\.id) == ["auto_r_20240229", "auto_r_20240331"])
}

@Test @MainActor func navigationAndGuardedUndo() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(directory: folder, testKey: SymmetricKey(size: .bits256))
    let report = try await db.stage(from: Fixture())
    try await db.activate(report)
    let before = try await db.rows(.syncQueue)
    try await db.remember(.ledger("l"))
    try await db.remember(.assistant(true))
    let device = try await db.rows(.preferences)
    let after = try await db.rows(.syncQueue)
    #expect(device.contains(["key": .string("lastLedgerId"), "value": .string("l")]))
    #expect(device.contains(["key": .string("personal-ledger-stats-mode"), "value": .string("ai")]))
    #expect(before == after)
    let shown = try await db.rows(.transactions)
    let deleted = try await db.updateExistingTransactions(shown, changes: ["isDeleted": .bool(true)], at: 50)
    #expect(deleted.first?["isDeleted"] == .bool(true))
    let restored = try await db.updateExistingTransactions(deleted, changes: ["isDeleted": .bool(false)], at: 51)
    #expect(restored.first?["attachments"] == shown.first?["attachments"])
    do {
        _ = try await db.updateExistingTransactions(shown, changes: ["note": .string("stale")], at: 52)
        Issue.record("A stale edit must be rejected")
    } catch LedgerFailure.sourceChanged {}
    let final = try await db.rows(.transactions)
    #expect(final == restored)
}

@Test func changingOneBudgetTargetKeepsAllOtherFields() throws {
    var budget = LedgerBudget([
        "future": .string("keep"),
        "targets": .object(["month": .object(["income": .number(123), "future": .bool(true)])]),
    ])
    try budget.apply(.enabled(true))
    try budget.apply(.display(.year))
    try budget.apply(.amount(.month, .expense, Decimal(45678) / 100))
    try budget.apply(.threshold(95))
    #expect(budget.enabled && budget.display == .year && budget.threshold == 95)
    #expect(budget.amount(.month, .income) == 123)
    #expect(budget.amount(.month, .expense) == Decimal(45678) / 100)
    #expect(budget.amount(.week, .expense) == 1000 && budget.amount(.year, .expense) == 60000)
    #expect(budget.fields["future"] == .string("keep"))
    #expect(budget.fields["targets"]?.object?["month"]?.object?["future"] == .bool(true))
    for invalid in [45, 52, 101] {
        do {
            try budget.apply(.threshold(invalid))
            Issue.record("Out-of-range or off-step threshold")
        } catch LedgerFailure.invalidRecord {}
    }
}

@Test @MainActor func historyAndLocalImagesDoNotScheduleAccountWork() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = SymmetricKey(size: .bits256)
    let db = try LedgerDatabase(directory: folder, testKey: key)
    let report = try await db.stage(from: Fixture())
    try await db.activate(report)
    let before = try await db.rows(.syncQueue)
    for i in 0..<12 { _ = try await db.updateSearchHistory("词\(i)") }
    let terms = try await db.updateSearchHistory(" 词7 ")
    #expect(terms.count == 10 && terms.first == "词7" && Set(terms).count == 10)
    _ = try await db.updateSearchHistory(nil)
    let reopened = try LedgerDatabase(directory: folder, testKey: key)
    let settings = try await reopened.localSettings()
    #expect(settings["searchHistory"] == .array([]))
    let never: @Sendable (URLRequest) async throws -> ImageDownload = { _ in throw LedgerFailure.unavailable }
    let local = try await reopened.attachment(key: "pending", load: never)
    let missing = try await reopened.attachment(key: "remote", load: never)
    #expect(local == Data([11, 22, 33]) && missing == nil)
    let after = try await reopened.rows(.syncQueue)
    #expect(before == after)
}

@Test func imageRequestUsesOriginalReadEndpoint() throws {
    let request = try LedgerDatabase.imageRequest(key: "folder/one #1", token: "fixture")
    #expect(request.httpMethod == "GET")
    #expect(request.url?.host == "sync.sssr.edu.kg")
    #expect(request.url?.path(percentEncoded: false) == "/image/folder/one #1")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
    #expect(request.httpBody == nil && request.url?.query == nil)
}
