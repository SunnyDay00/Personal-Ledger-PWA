import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

private let historyTime: Int64 = 1_800_000_000_000

private func historyItem(
    _ key: String, _ type: String, _ time: Int64, details: String? = nil, book: String = "life"
) -> SourceRecord {
    var fields: Fields = [
        "id": .string(key), "type": .string(type), "ledgerId": .string(book),
        "targetId": .string("target-" + key), "timestamp": .number(Decimal(time)),
    ]
    if let details { fields["details"] = .string(details) }
    return SourceRecord(id: key, value: fields)
}

func reviewOperations() -> [SourceRecord] {
    [
        historyItem("01", "legacy", historyTime - 360_000),
        historyItem("02", "export", historyTime - 300_000, details: "导出个人生活账本"),
        historyItem("03", "import", historyTime - 240_000, details: "导入账单"),
        historyItem("04", "restore", historyTime - 180_000, details: "撤回删除"),
        historyItem("05", "delete", historyTime - 120_000, details: "批量删除 2 条"),
        historyItem("06", "edit", historyTime - 60_000, details: "编辑分类：餐饮"),
        historyItem("07", "add", historyTime, details: "Add 买入 202", book: "trade"),
    ]
}

@MainActor private func withOperations(
    _ initial: [SourceRecord] = [], _ body: @MainActor (LedgerDatabase) async throws -> Void
) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("操作历史验收不得发出网络请求")
            throw LedgerFailure.unavailable
        })
    let report = try await db.stage(from: HomeReviewSource(operations: initial))
    try await db.activate(report)
    try await body(db)
}

@Test func operationTypesAndLocalClock() throws {
    let values = reviewOperations().reversed().map { OperationAppearance($0.value.text("type")) }
    #expect(values.map(\.label) == ["新增", "编辑", "删除", "撤回", "导入", "导出", "legacy"])
    #expect(values.map(\.icon) == ["Plus", "Edit3", "Trash2", "RotateCcw", "Download", "Upload", "Info"])
    let zone = try #require(TimeZone(identifier: "Asia/Shanghai"))
    let day = Date(ms: 1_704_067_200_000)
    #expect(OperationAppearance.clock(in: zone).string(from: day) == "2024/01/01 08:00")
    #expect(OperationAppearance.clock(in: .gmt).string(from: day) == "2024/01/01 00:00")
}

@Test @MainActor func operationHistoryIncludesEveryBookAndAllMigratedRows() async throws {
    let records = (0..<61).map { historyItem(String(format: "%03d", $0), "edit", historyTime - 1_000_000) }
    try await withOperations(records + reviewOperations()) { db in
        let before = try await db.rows(.operationLogs)
        let model = LedgerHomeModel(database: db)
        await model.refresh()
        model.select(.settings)
        model.settingsDestination = .history
        let history = try await model.preferences.operationHistory()
        #expect(history.count == 68)
        #expect(history.first?.text == "Add 买入 202")
        #expect(history[6].text == "target-01")
        #expect(history[7].id == "060" && history.last?.id == "000")
        let after = try await db.rows(.operationLogs)
        let sync = try await model.preferences.logs()
        let queue = try await db.rows(.syncQueue)
        #expect(after == before && sync.isEmpty && queue.isEmpty)
        model.settingsDestination = nil
        do {
            _ = try await model.preferences.operationHistory()
            Issue.record("离开操作历史后不应读取旧页面内容")
        } catch is CancellationError {}
    }
}

@Test @MainActor func operationDetailsDoNotIncludeNotesOrSettings() async throws {
    try await withOperations { db in
        let payload: Fields = [
            "ledgerId": .string("life"), "type": .string("expense"), "categoryId": .string("food"),
            "note": .string("private-note"), "amount": .number(42), "date": .number(Decimal(historyTime)),
            "attachments": .array([]),
        ]
        try await db.saveEntry(EntrySave(id: "new", original: nil, fields: payload), at: historyTime)
        let input = try await db.homeInput()
        let row = try #require(input.rows.first { $0.recordID == "new" })
        var changed = payload
        changed["amount"] = .number(37)
        try await db.saveEntry(EntrySave(id: "new", original: row, fields: changed), at: historyTime + 1)
        try await db.apply(
            [LocalEdit(.settings, id: "main", changes: ["enableHaptics": .bool(false)])], at: historyTime + 2)
        let history = try await db.operationHistory()
        #expect(history.map(\.text) == ["Update amount 37", "Add 支出 42"])
        let all = try await db.rows(.operationLogs)
        let text = String(decoding: try canonical(all), as: UTF8.self)
        #expect(!text.contains("private-note") && !text.contains("enableHaptics"))
        let queue = try await db.rows(.syncQueue)
        #expect(Set(queue.map(\.recordID)) == ["transaction:new", "settings:main"])
    }
}

@Test @MainActor func operationDeleteUndoAndStaleEdits() async throws {
    try await withOperations { db in
        let input = try await db.homeInput()
        let coffee = try #require(input.rows.first { $0.recordID == "coffee" })
        let removed = try await db.updateExistingTransactions(
            [coffee], changes: ["isDeleted": .bool(true)], at: historyTime)
        _ = try await db.updateExistingTransactions(
            removed, changes: ["isDeleted": .bool(false)], at: historyTime + 1)
        do {
            _ = try await db.updateExistingTransactions(
                [coffee], changes: ["note": .string("stale")], at: historyTime + 2)
            Issue.record("过期行不可修改或追加历史")
        } catch LedgerFailure.sourceChanged {}
        let history = try await db.operationHistory()
        #expect(history.map(\.type) == ["restore", "delete"])
        #expect(history.map(\.text) == ["撤回删除", "Delete 12.5"])
    }
}

@Test @MainActor func operationBatchOneRowRemainsBatchOnUndo() async throws {
    try await withOperations { db in
        let model = LedgerHomeModel(database: db)
        await model.refresh()
        let row = try #require(model.input?.rows.first { $0.recordID == "travel" })
        let deleted = await model.update([row], changes: ["isDeleted": .bool(true)], batch: true)
        #expect(deleted)
        let undone = await model.update(model.undoRows, changes: ["isDeleted": .bool(false)])
        #expect(undone)
        let history = try await db.operationHistory()
        #expect(history.count == 2)
        #expect(Set(history.map(\.text)) == ["批量删除 1 条", "撤回批量删除 1 条"])
    }
}

@Test @MainActor func operationBatchManyRowsAndRollback() async throws {
    try await withOperations { db in
        let input = try await db.homeInput()
        let expenses = input.rows.filter { $0["ledgerId"] == .string("life") && $0["type"] == .string("expense") }
        let updated = try await db.updateExistingTransactions(
            expenses, changes: ["note": .string("batch")], at: historyTime)
        let removed = try await db.updateExistingTransactions(
            updated, changes: ["isDeleted": .bool(true)], at: historyTime + 1)
        let restored = try await db.updateExistingTransactions(
            removed, changes: ["isDeleted": .bool(false)], at: historyTime + 2)
        let before = try await db.rows(.syncQueue)
        do {
            _ = try await db.updateExistingTransactions(
                restored, changes: ["categoryId": .string("work")], at: historyTime + 3)
            Issue.record("支出不可改为收入分类")
        } catch LedgerFailure.invalidRecord {}
        let history = try await db.operationHistory()
        #expect(history.map(\.text) == ["撤回批量删除 2 条", "批量删除 2 条", "Batch update 2 items"])
        let after = try await db.rows(.syncQueue)
        #expect(after == before && after.count == 2)
    }
}

@Test @MainActor func operationCSVMatchesOriginalAddPath() async throws {
    try await withOperations { db in
        let input = try await db.homeInput()
        let book = try #require(input.books.first { $0.recordID == "life" })
        _ = try await db.exportLedgerCSV(book, start: "", end: "", at: historyTime)
        let before = try await db.operationHistory()
        #expect(before.isEmpty)
        let csv = Data(
            "id,ledgerId,amount,type,categoryId,date,note,createdAt,updatedAt\nextra,,9,expense,餐饮,1720000000000,外卖,1,1"
                .utf8)
        let result = try await db.importLedgerCSV(csv, into: book, at: historyTime + 1)
        let history = try await db.operationHistory()
        #expect(result.added == 1)
        #expect(history.contains { $0.type == "add" && $0.text == "Add 支出 9" })
        #expect(history.allSatisfy { $0.type == "add" })
    }
}
