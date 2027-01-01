import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

// 2024-01-01 08:00 UTC, Monday. No account, private files or remote requests.
private let monday: Int64 = 1_704_096_000_000
private let fullDay: Int64 = 86_400_000

@MainActor private func withAutoRecords(_ test: @MainActor (LedgerDatabase) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("自动记录验收不应发起网络请求")
            throw LedgerFailure.unavailable
        })
    let report = try await db.stage(from: HomeReviewSource())
    try await db.activate(report)
    try await test(db)
}

private func recurringExpense() -> AutoRecordDraft {
    var draft = AutoRecordDraft(at: Date(ms: monday), zone: .gmt)
    draft.name = " 午餐 "
    draft.amount = "12.345"
    draft.ledgerID = "life"
    draft.categoryID = "food"
    return draft
}

private func firstRule(_ db: LedgerDatabase) async throws -> AutoRecordRule {
    let snapshot = try await db.homeInput()
    return try #require(snapshot.automaticRules.first)
}

@Test @MainActor func automaticTwoStepsAndBookFallback() async throws {
    try await withAutoRecords { db in
        let model = LedgerHomeModel(database: db)
        await model.refresh()
        #expect(model.switchBook("trade"))
        model.select(.settings)
        model.settingsDestination = .autoRecords
        let page = try #require(model.preferences.autoRecords)
        page.open()
        #expect(page.books.map(\.recordID) == ["life"])
        #expect(page.draft.ledgerID == "life" && page.draft.icon == "Clock")
        #expect(CategoryIconTab.tabs.first?.icons.count == 176)
        #expect(page.draft.categoryID == "food" && page.draft.schedule.label == "每天 08:00")
        page.next()
        #expect(page.step == .basic && model.errorMessage == "请输入记录名称")
        model.errorMessage = nil
        page.draft.name = "  发薪  "
        page.next()
        #expect(page.step == .rule)
        page.selectType("income")
        #expect(page.draft.categoryID == "work")
        page.draft.amount = "500"
        page.back()
        #expect(page.draft.amount == "500")
        page.next()
        await page.apply(.save(page.draft))
        #expect(!page.presenting && page.list.income == 500)
        #expect(page.list.rows.first?.subtitle == "个人生活 · 收入 · 工资")
        #expect(page.list.rows.first?.rule.name == "发薪")
        model.settingsDestination = nil
        #expect(model.preferences.autoRecords == nil)
    }
}

@Test func automaticDatesAndUnknownFields() throws {
    var draft = recurringExpense()
    #expect(draft.schedule.weekdays == [1] && draft.schedule.dayOfMonth == 1)
    draft.schedule.kind = .weekly
    draft.schedule.weekdays = [5, 1, 0]
    let raw = try draft.saved(
        over: ["extra": .string("kept"), "schedule": .object(["future": .bool(true)])], at: monday)
    #expect(raw["amount"] == .number(Decimal(1235) / 100))
    #expect(raw["extra"] == .string("kept") && raw["schedule"]?.object?["future"] == .bool(true))
    let rule = try #require(AutoRecordRule(raw))
    #expect(rule.schedule.label == "每周周日、周一、周五 08:00")
    let due = try Schedule.occurrences(raw, now: monday + 7 * fullDay, zone: .gmt)
    #expect(due.map(\.time) == [monday + 4 * fullDay, monday + 6 * fullDay, monday + 7 * fullDay])
    draft.schedule.kind = .daily
    let daily = try draft.saved(over: raw, at: monday)
    #expect(daily["schedule"]?.object?["weekdays"] == nil)
    let long = try Schedule.occurrences(daily, now: monday + 400 * fullDay, zone: .gmt)
    #expect(long.count == 366 && long.last?.time == monday + 366 * fullDay)
}

@Test func automaticLocalDateAndClockChange() throws {
    var draft = recurringExpense()
    draft.schedule.time = "00:30"
    let china = try #require(TimeZone(identifier: "Asia/Shanghai"))
    let raw = try draft.saved(over: nil, at: monday)
    let due = try Schedule.occurrences(raw, now: monday + fullDay, zone: china)
    #expect(due.first?.id.hasSuffix("_20240102") == true)
    #expect(due.first?.time == monday + 30_600_000)
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    draft.schedule.time = "08:00"
    let march = try draft.saved(over: nil, at: monday + 67 * fullDay)
    let spring = try Schedule.occurrences(march, now: monday + 70 * fullDay, zone: zone)
    let lastTwo = spring.suffix(2).map(\.time)
    try #require(lastTwo.count == 2)
    #expect(lastTwo[1] - lastTwo[0] == 23 * 3_600_000)
}

@Test @MainActor func automaticInvalidDraftNeverQueues() async throws {
    try await withAutoRecords { db in
        let before = try await db.rows(.syncQueue)
        for (field, problem) in [
            ("trade", AutoRecordIssue.book), ("income", .category), ("zero", .amount),
            ("garbage", .amount), ("clock", .time), ("weekly", .weekdays),
        ] {
            var draft = recurringExpense()
            switch field {
            case "trade": draft.ledgerID = "trade"
            case "income": draft.type = "income"
            case "zero": draft.amount = "0.004"
            case "garbage": draft.amount = "2.3元"
            case "clock": draft.schedule.time = "24:00"
            default:
                draft.schedule.kind = .weekly
                draft.schedule.weekdays = []
            }
            do {
                try await db.changeAutoRecords(.save(draft), at: monday)
                Issue.record("应拒绝无效规则")
            } catch let issue as AutoRecordIssue {
                #expect(issue == problem)
            }
        }
        let after = try await db.rows(.syncQueue)
        let input = try await db.homeInput()
        #expect(before == after && input.automaticRules.isEmpty)
    }
}

@Test @MainActor func automaticCatchUpWhileEditingDoesNotRewind() async throws {
    try await withAutoRecords { db in
        try await db.changeAutoRecords(.save(recurringExpense()), at: monday)
        let rule = try await firstRule(db)
        var edit = AutoRecordDraft(rule)
        edit.name = "晚餐"
        let now = monday + fullDay + 1000
        let run = try await db.runAutoRecords(at: now, zone: .gmt)
        #expect(run.added == 1 && run.advanced == 1)
        let rows = try await db.rows(.transactions)
        let id = "auto_\(rule.id)_20240102"
        let row = try #require(rows.first { $0.recordID == id })
        #expect(row["date"]?.millis == monday + fullDay && row["createdAt"]?.millis == now)
        #expect(row["note"] == .string("午餐") && row["attachments"] == .array([]))
        let logs = try await db.rows(.operationLogs)
        #expect(logs.first { $0["targetId"] == .string(id) }?["details"] == .string("Add 支出 12.35"))
        let settings = try await db.localSettings()
        #expect(settings["categoryNotes"]?.object?["food"]?.array?.first == .string("午餐"))
        let queued = try await db.rows(.syncQueue)
        #expect(Set(queued.map(\.recordID)).isSuperset(of: ["settings:main", "transaction:" + id]))
        try await db.changeAutoRecords(.save(edit), at: now + 1)
        let updated = try await firstRule(db)
        #expect(updated.createdAt == monday && updated.lastRunAt == monday + fullDay)
        #expect(updated.name == "晚餐")
        do {
            try await db.changeAutoRecords(.delete(rule), at: now + 2)
            Issue.record("过期快照不可删除更新后的规则")
        } catch AutoRecordIssue.changed {}
        try await db.changeAutoRecords(.delete(updated), at: now + 3)
        let snapshot = try await db.homeInput()
        #expect(snapshot.automaticRules.isEmpty && snapshot.rows.contains { $0.recordID == id })
    }
}

@Test @MainActor func automaticExistingAndDeletedRowsWinOverReplayedCursor() async throws {
    try await withAutoRecords { db in
        try await db.changeAutoRecords(.save(recurringExpense()), at: monday)
        let original = try await db.localSettings()
        let stored = try #require(original["autoRecords"])
        let rule = try await firstRule(db)
        let now = monday + 2 * fullDay
        let added = try await db.catchUp(at: now, zone: .gmt)
        #expect(added == 2)
        let deleted = "auto_\(rule.id)_20240102"
        try await db.apply(
            [
                LocalEdit(.transactions, id: deleted, changes: ["isDeleted": .bool(true)]),
                LocalEdit(.settings, id: "main", changes: ["autoRecords": stored]),
            ], at: now + 1)
        let run = try await db.runAutoRecords(at: now + 2, zone: .gmt)
        #expect(run.added == 0 && run.advanced == 1)
        let repeated = try await db.runAutoRecords(at: now + 3, zone: .gmt)
        #expect(repeated == AutoRecordRun())
        let rows = try await db.rows(.transactions).filter { $0.recordID.hasPrefix("auto_") }
        #expect(rows.count == 2 && rows.first(where: { $0.recordID == deleted })?.isLive == false)
        let last = try await firstRule(db)
        #expect(last.lastRunAt == now)
    }
}

@Test @MainActor func automaticPausesPreserveAmountsAndCursor() async throws {
    try await withAutoRecords { db in
        try await db.changeAutoRecords(.save(recurringExpense()), at: monday)
        let expense = try await firstRule(db)
        var wage = recurringExpense()
        wage.name = "收入"
        wage.type = "income"
        wage.categoryID = "work"
        wage.amount = "25"
        try await db.changeAutoRecords(.save(wage), at: monday + 1)
        do {
            try await db.changeAutoRecords(.all(false, expected: [expense]), at: monday + 2)
            Issue.record("不能用旧列表批量覆盖新规则")
        } catch AutoRecordIssue.changed {}
        let both = try await db.homeInput()
        try await db.changeAutoRecords(.all(false, expected: both.automaticRules), at: monday + 3)
        let paused = try await db.homeInput()
        let list = AutoRecordList(paused)
        #expect(list.enabled == 0 && list.expense == Decimal(1235) / 100 && list.income == 25)
        let now = monday + 2 * fullDay
        let skipped = try await db.catchUp(at: now, zone: .gmt)
        #expect(skipped == 0)
        let first = try #require(paused.automaticRules.first)
        try await db.changeAutoRecords(.toggle(first), at: now + 1)
        let resumed = try await db.catchUp(at: now + 2, zone: .gmt)
        #expect(resumed == 2)
    }
}

@Test @MainActor func automaticUnusableRulesArePreservedWithoutPosting() async throws {
    try await withAutoRecords { db in
        var missing = try recurringExpense().saved(over: nil, at: monday)
        missing["categoryId"] = .string("gone")
        var buy = try recurringExpense().saved(over: nil, at: monday)
        buy["ledgerId"] = .string("trade")
        let duplicate = try recurringExpense().saved(over: nil, at: monday)
        let stored = LedgerValue.array([
            .object(missing), .object(buy), .object(duplicate), .object(duplicate), .null,
        ])
        try await db.apply([LocalEdit(.settings, id: "main", changes: ["autoRecords": stored])], at: monday)
        let input = try await db.homeInput()
        let list = AutoRecordList(input)
        #expect(list.rows.count == 2 && list.rows.allSatisfy(\.invalid))
        let added = try await db.catchUp(at: monday + fullDay, zone: .gmt)
        let result = try await db.localSettings()
        #expect(added == 0 && result["autoRecords"] == stored)
    }
}

@Test @MainActor func automaticForegroundResumesOffline() async throws {
    try await withAutoRecords { db in
        try await db.changeAutoRecords(.save(recurringExpense()), at: monday)
        let model = LedgerHomeModel(database: db)
        model.syncStatus.online = false
        await model.refresh()
        let now = Date(ms: monday + 2 * fullDay)
        model.preferences.active = false
        await model.preferences.tick(now: now)
        let original = try await firstRule(db)
        #expect(original.lastRunAt == 0)
        model.preferences.active = true
        await model.preferences.tick(now: now)
        let resumed = try await firstRule(db)
        #expect(resumed.lastRunAt > monday)
        #expect(model.input?.automaticRules.first == resumed)
    }
}
