import CryptoKit
import Foundation
import Testing

@testable import LedgerCore

@MainActor private final class HistorySource: LegacySource {
    let tables: [String: [SourceRecord]] = [
        "ledgers": [SourceRecord(id: "life", value: ["id": .string("life"), "name": .string("生活")])],
        "aiConfig": [SourceRecord(id: "main", value: ["id": .string("main"), "apiKey": .string("fixture")])],
        "settings": [
            SourceRecord(
                id: "main",
                value: [
                    "key": .string("main"), "value": .object(["aiConfig": .object(["apiKey": .string("")])]),
                ])
        ],
        "aiConversations": [
            SourceRecord(
                id: "a",
                value: [
                    "id": .string("a"), "title": .string("消费"), "defaultLedgerId": .string("life"),
                    "updatedAt": .number(10), "createdAt": .number(1), "extra": .string("保留"),
                    "contextSummary": .string("原摘要"), "summarizedThroughMessageId": .string("q"),
                ]),
            SourceRecord(
                id: "b",
                value: [
                    "id": .string("b"), "title": .string("最近"), "defaultLedgerId": .string("life"),
                    "updatedAt": .number(20), "createdAt": .number(15),
                ]),
        ],
        "aiMessages": [
            SourceRecord(
                id: "answer",
                value: [
                    "id": .string("answer"), "role": .string("assistant"), "conversationId": .string("a"),
                    "content": .string("两笔"), "status": .string("complete"), "createdAt": .number(3),
                    "queryTraces": .array([
                        .object([
                            "tool": .string("find_transactions"), "label": .string("交易"),
                            "ledgerNames": .array([.string("生活")]), "recordCount": .number(2),
                            "filters": .array([.string("餐饮")]), "truncated": .bool(true),
                        ])
                    ]),
                ]),
            SourceRecord(
                id: "other",
                value: [
                    "id": .string("other"), "role": .string("assistant"), "conversationId": .string("b"),
                    "status": .string("cancelled"), "createdAt": .number(18), "content": .string("已停止生成"),
                ]),
            SourceRecord(
                id: "q",
                value: [
                    "id": .string("q"), "role": .string("user"), "conversationId": .string("a"),
                    "status": .string("complete"), "content": .string("几笔？"), "createdAt": .number(2),
                ]),
        ],
    ]

    func inventory() async throws -> Inventory {
        Inventory(
            sources: [.init(name: "FinanceDB_v9", version: 50, counts: tables.mapValues(\.count))],
            preferences: ["personal-ledger-ai-active-conversation": "a"])
    }

    func page(source: String, table: String, after: String?) async throws -> [SourceRecord] {
        after == nil ? (tables[table] ?? []) : []
    }

    func chunk(source: String, table: String, id: String, offset: Int) async throws -> Data {
        throw LedgerFailure.invalidRecord
    }

    func open(_ folder: URL, key: SymmetricKey) async throws -> LedgerDatabase {
        let db = try LedgerDatabase(directory: folder, testKey: key)
        let report = try await db.stage(from: self)
        try await db.activate(report)
        return db
    }
}

@Test @MainActor func restoreLegacyAssistantAndKeepDeviceSelection() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = SymmetricKey(size: .bits256)
    let db = try await HistorySource().open(folder, key: key)
    let loaded = try await db.assistantHistory(.restore, ledgerID: "life", at: 100)
    #expect(loaded.conversations.map(\.id) == ["b", "a"])
    #expect(loaded.active.id == "a" && loaded.active.contextSummary == "原摘要")
    #expect(loaded.messages.map(\.id) == ["q", "answer"])
    let trace = try #require(loaded.messages.last?.queryTraces.first)
    #expect(trace.recordCount == 2 && trace.truncated && trace.ledgerNames == ["生活"])
    try await db.saveAssistantSummary("更新摘要", through: "answer", in: loaded)
    let selected = try await db.assistantHistory(.select("b"), ledgerID: "life", at: 101)
    #expect(selected.messages.first?.status == .cancelled)
    let reopened = try LedgerDatabase(directory: folder, testKey: key)
    let again = try await reopened.assistantHistory(.restore, ledgerID: "life", at: 102)
    #expect(again.active.id == "b")
    let older = try #require(again.conversations.last)
    #expect(older.contextSummary == "更新摘要" && older.summarizedThroughMessageID == "answer")
    #expect(older.source.value["extra"] == .string("保留"))
    let settings = try await reopened.localSettings()
    #expect(settings["aiConfig"]?.object?["apiKey"] == .string(""))
}

@Test @MainActor func replyRetryAndCancellationAreLocal() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try await HistorySource().open(folder, key: SymmetricKey(size: .bits256))
    let fresh = try await db.assistantHistory(.new, ledgerID: "life", at: 100)
    #expect(fresh.active.title == "新对话" && fresh.messages.isEmpty)
    let turn = try await db.beginAssistantTurn(.question(" 本月\n  支出 "), in: fresh, at: 101)
    #expect(turn.snapshot.active.title == "本月 支出")
    #expect(turn.context.count == 1 && turn.reply.status == .streaming)
    let persisted = try await db.assistantHistory(.restore, ledgerID: "life", at: 102)
    #expect(persisted.messages.map(\.role) == [.user])
    let first = try await db.finishAssistantTurn(turn, result: .error(""), at: 103)
    let failed = try await db.assistantHistory(.restore, ledgerID: "life", at: 104)
    let retry = try await db.beginAssistantTurn(.retry(first.id), in: failed, at: 105)
    #expect(retry.context == turn.context)
    let interrupted = try await db.assistantHistory(.restore, ledgerID: "life", at: 106)
    #expect(interrupted.messages.last == first)
    let result = try await db.finishAssistantTurn(retry, result: .cancelled("部分内容"), at: 107)
    let stopped = try await db.assistantHistory(.restore, ledgerID: "life", at: 108)
    #expect(stopped.messages.count == 2 && stopped.messages.last?.content == "部分内容")
    let finalTry = try await db.beginAssistantTurn(.retry(result.id), in: stopped, at: 109)
    let trace = AssistantTrace(fields: ["label": .string("分类统计"), "recordCount": .number(0)])
    try await db.finishAssistantTurn(finalTry, result: .complete("零笔", traces: [trace]), at: 110)
    let final = try await db.assistantHistory(.restore, ledgerID: "life", at: 111)
    #expect(final.messages.last?.queryTraces == [trace] && final.active.updatedAt == 110)
    do {
        try await db.finishAssistantTurn(finalTry, result: .error("迟到的错误"), at: 112)
        Issue.record("不能重复提交旧回复")
    } catch LedgerFailure.sourceChanged {}
    let queue = try await db.rows(.syncQueue)
    let log = try await db.rows(.operationLogs)
    #expect(queue.isEmpty && log.isEmpty)
}

@Test @MainActor func removingHistoryIsAtomicAndDoesNotRestoreDeletedConversations() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try await HistorySource().open(folder, key: SymmetricKey(size: .bits256))
    let history = try await db.assistantHistory(.restore, ledgerID: "life", at: 90)
    let turn = try await db.beginAssistantTurn(.question("上月收入"), in: history, at: 100)
    do {
        _ = try await db.assistantHistory(.clear(history), ledgerID: "life", at: 101)
        Issue.record("旧确认不应清除刚写入的问题")
    } catch LedgerFailure.sourceChanged {}
    let remaining = try await db.assistantHistory(.delete("a", in: turn.snapshot), ledgerID: "life", at: 102)
    #expect(remaining.active.id == "b" && remaining.messages.map(\.id) == ["other"])
    do {
        try await db.finishAssistantTurn(turn, result: .complete("迟到的回复", traces: []), at: 103)
        Issue.record("不能恢复已删除的会话")
    } catch LedgerFailure.sourceChanged {}
    do {
        _ = try await db.assistantHistory(.clear(remaining), ledgerID: "missing", at: 104)
        Issue.record("新会话无法建立时应回滚清空操作")
    } catch LedgerFailure.invalidRecord {}
    let restored = try await db.assistantHistory(.restore, ledgerID: "life", at: 105)
    #expect(restored.messages == remaining.messages && restored.conversations == remaining.conversations)
    let clear = try await db.assistantHistory(.clear(restored), ledgerID: "life", at: 106)
    #expect(clear.conversations.count == 1 && clear.active.title == "新对话" && clear.messages.isEmpty)
    let keys = try await db.rows(.aiConfig)
    let all = try await db.rows(.aiMessages)
    let books = try await db.rows(.ledgers)
    #expect(keys.count == 1 && all.isEmpty && books.count == 1)
}
