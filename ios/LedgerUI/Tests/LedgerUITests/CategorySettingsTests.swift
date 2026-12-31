import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

private let editTime: Int64 = 1_800_000_000_000

@MainActor private func withCategories(
    _ id: String = "life",
    _ test: @MainActor (LedgerDatabase, Fields) async throws -> Void
) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("分类验收不应发出网络请求")
            throw LedgerFailure.unavailable
        })
    let report = try await db.stage(from: HomeReviewSource())
    try await db.activate(report)
    try await db.remember(.ledger(id))
    let input = try await db.homeInput()
    let book = try #require(input.selectedBook)
    try await test(db, book)
}

private func expense(_ key: String, _ name: String, _ order: Int) -> LocalEdit {
    LocalEdit(
        .categories, id: key,
        changes: [
            "name": .string(name), "order": .count(order), "icon": .string("Circle"),
            "type": .string("expense"), "ledgerId": .string("life"), "isDeleted": .bool(false),
        ])
}

@Test func originalCategoryIconTabsAndLabels() throws {
    let tabs = CategoryIconTab.tabs
    #expect(tabs.count == 14 && tabs.first?.label == "全部")
    let all = try #require(tabs.first?.icons)
    #expect(all.count == 176 && Set(all.map(\.name)).count == 176)
    #expect(all.map(\.label) == tabs.dropFirst().flatMap(\.icons).map(\.label))
}

@Test @MainActor func hiddenGroupsStillOwnMembersAndFilterOnlyMovesVisibleSlots() async throws {
    try await withCategories { db, book in
        try await db.apply(
            [
                expense("a", "甲", 2), expense("b", "乙", 3),
                LocalEdit(.categories, id: "bus", changes: ["order": .number(4)]),
            ], at: editTime)
        let first = try await db.categoryCatalog(for: book)
        _ = try await db.changeCategories(.visibility("daily"), in: first, at: editTime + 1)
        let hidden = try await db.categoryCatalog(for: book)
        #expect(hidden.hidden == ["daily"] && hidden.owners["food"] == "daily")
        #expect(hidden.categories("expense", ungrouped: true).map(\.recordID) == ["a", "b"])
        let input = try await db.homeInput()
        let draft = EntryDraft(input: input, current: "life", type: .expense, clipboardImage: nil)
        #expect(draft.sections.groups.isEmpty && draft.sections.others.count == 4)
        _ = try await db.changeCategories(.move("b", over: "a", onlyUngrouped: true), in: hidden, at: editTime + 2)
        let final = try await db.categoryCatalog(for: book)
        #expect(final.categories("expense").map(\.recordID) == ["food", "b", "a", "bus"])
        #expect(final.owners == first.owners)
    }
}

@Test @MainActor func groupsOwnEachMemberOnceAndRemovalKeepsRecords() async throws {
    try await withCategories { db, book in
        let before = try await db.homeInput()
        let old = try await db.categoryCatalog(for: book)
        let conflict = CategoryGroupDraft(name: "已归组", members: ["food"])
        do {
            _ = try await db.changeCategories(.group(conflict), in: old, at: editTime)
            Issue.record("不能强占其他组的成员")
        } catch CategoryIssue.taken {}
        let create = CategoryGroupDraft(name: " 收入 ", members: ["work", "work", "goods", "missing"])
        _ = try await db.changeCategories(.group(create), in: old, at: editTime)
        let saved = try await db.categoryCatalog(for: book)
        let id = try #require(saved.owners["work"])
        #expect(saved.members[id] == ["work"] && saved.groups.last?["name"] == .string("收入"))
        do {
            _ = try await db.changeCategories(.removeGroups(["daily"]), in: old, at: editTime + 1)
            Issue.record("不使用过期的分组快照")
        } catch CategoryIssue.changed {}
        _ = try await db.changeCategories(.moveGroup(id, up: true), in: saved, at: editTime + 2)
        let moved = try await db.categoryCatalog(for: book)
        #expect(moved.groups.first?.recordID == id)
        _ = try await db.changeCategories(.removeGroups([id, "daily"]), in: moved, at: editTime + 3)
        let after = try await db.homeInput()
        #expect(after.groups.isEmpty && after.categories == before.categories && after.rows == before.rows)
    }
}

@Test @MainActor func categoryTransferKeepsAmountsDatesAttachmentsRulesNotesAndDeletionFlags() async throws {
    try await withCategories { db, book in
        let rule: Fields = [
            "id": .string("schedule"), "ledgerId": .string("life"), "categoryId": .string("food"),
            "enabled": .bool(false),
        ]
        let foreign: Fields = [
            "id": .string("ignored"), "ledgerId": .string("trade"), "categoryId": .string("goods"),
        ]
        let notes: Fields = ["food": .strings(["午饭", "早餐"]), "bus": .strings(["早餐", "通勤"])]
        try await db.apply(
            [
                LocalEdit(
                    .settings, id: "main",
                    changes: ["autoRecords": .records([rule, foreign]), "categoryNotes": .object(notes)]),
                LocalEdit(
                    .transactions, id: "removed",
                    changes: [
                        "ledgerId": .string("life"), "categoryId": .string("food"),
                        "isDeleted": .bool(true), "note": .string("已删"),
                    ]),
            ], at: editTime)
        let before = try await db.categoryCatalog(for: book)
        let original = try await db.rows(.transactions)
        #expect(before.rules["food"] == 1 && before.records["food"] == 1)
        #expect(before.targets(for: "food").map(\.recordID) == ["bus"])
        do {
            _ = try await db.changeCategories(.remove("food"), in: before, at: editTime + 1)
            Issue.record("有账目的分类必须先转移")
        } catch CategoryIssue.inUse {}
        for bad in ["work", "goods", "food"] {
            do {
                _ = try await db.changeCategories(.transfer("food", to: bad), in: before, at: editTime + 1)
                Issue.record("不能转移到其他账本、类型或自身")
            } catch CategoryIssue.target {}
        }
        let result = try await db.changeCategories(.transfer("food", to: "bus"), in: before, at: editTime + 1)
        let after = try await db.categoryCatalog(for: book)
        #expect(result.moved == 1 && result.removed == 1)
        #expect(after.members["daily"] == ["bus"] && after.records["bus"] == 2)
        let all = try await db.rows(.transactions)
        for row in original {
            let copy = try #require(all.first { $0.recordID == row.recordID })
            var expected = row
            if row["categoryId"] == .string("food") {
                expected["categoryId"] = .string("bus")
                expected["updatedAt"] = copy["updatedAt"]
            }
            #expect(copy == expected)
        }
        let settings = try await db.localSettings()
        #expect(settings.list("autoRecords").first?["categoryId"] == .string("bus"))
        #expect(settings.list("autoRecords").last == foreign)
        #expect(settings["categoryNotes"]?.object?["bus"] == .strings(["早餐", "通勤", "午饭"]))
        #expect(settings["categoryNotes"]?.object?["food"] == nil)
        let queue = try await db.rows(.syncQueue)
        let tasks = Dictionary(uniqueKeysWithValues: queue.map { ($0.recordID, $0.text("operation")) })
        #expect(tasks["transaction:removed"] == "delete" && tasks["category:food"] == "delete")
        #expect(tasks["transaction:coffee"] == "upsert" && tasks["categoryGroup:daily"] == "upsert")
        #expect(tasks["settings:main"] == "upsert")
    }
}

@Test @MainActor func ruleOnlyRequiresTransferAndDestinationKeepsOwnGroup() async throws {
    try await withCategories { db, book in
        let rule: Fields = ["ledgerId": .string("life"), "categoryId": .string("new"), "enabled": .bool(false)]
        try await db.apply(
            [
                expense("new", "其他", 6),
                LocalEdit(
                    .categoryGroups, id: "extra",
                    changes: ["ledgerId": .string("life"), "categoryIds": .strings(["new"]), "order": .number(2)]),
                LocalEdit(.settings, id: "main", changes: ["autoRecords": .records([rule])]),
            ], at: editTime)
        let first = try await db.categoryCatalog(for: book)
        #expect(first.requiresTransfer("new") && first.records["new"] == nil)
        _ = try await db.changeCategories(.transfer("new", to: "food"), in: first, at: editTime + 1)
        let next = try await db.categoryCatalog(for: book)
        #expect(next.members["extra"] == [] && next.owners["food"] == "daily" && next.rules["food"] == 1)
    }
}

@Test @MainActor func categoryTradeTypeLockFeesAndCompatibleTargets() async throws {
    try await withCategories("trade") { db, book in
        let first = try await db.categoryCatalog(for: book)
        let goods = try #require(first.items.first)
        #expect(first.trading && first.targets(for: "goods").isEmpty)
        var draft = CategoryDraft(type: "trade", original: goods)
        draft.cardKey = true
        do {
            _ = try await db.changeCategories(.save(draft), in: first, at: editTime)
            Issue.record("已有交易不可切换为卡密")
        } catch CategoryIssue.locked {}
        draft.cardKey = false
        draft.buyRate = "2.50"
        draft.sellRate = "1,25"
        draft.buyCurrency = "USD"
        draft.sellCurrency = "EUR"
        _ = try await db.changeCategories(.save(draft), in: first, at: editTime)
        let changed = try await db.categoryCatalog(for: book)
        let saved = try #require(changed.items.first)
        #expect(saved["buyFeeRate"] == .number(2.5) && saved["sellFeeRate"] == .number(1.25))
        #expect(saved["buyCurrency"] == .string("USD") && saved["sellCurrency"] == .string("EUR"))
        var add = CategoryDraft(type: "trade")
        add.cardKey = true
        add.name = "商品"
        _ = try await db.changeCategories(.save(add), in: changed, at: editTime + 1)
        let both = try await db.categoryCatalog(for: book)
        #expect(both.targets(for: "goods").isEmpty && both.hasDuplicates)
        let result = try await db.changeCategories(.clean, in: both, at: editTime + 2)
        #expect(result.removed == 0 && result.protectedDuplicates == 1)
    }
}

@Test @MainActor func cleanupPrefersLocalAndNewestAndProtectsForeignReferences() async throws {
    try await withCategories { db, book in
        try await db.apply(
            [
                expense("new-food", " 餐饮 ", 5),
                LocalEdit(
                    .categories, id: "foreign", changes: ["type": .string("expense"), "name": .string("餐饮")]),
                LocalEdit(
                    .settings, id: "main",
                    changes: [
                        "autoRecords": .records([["ledgerId": .string("trade"), "categoryId": .string("foreign")]])
                    ]),
            ], at: editTime)
        let first = try await db.categoryCatalog(for: book)
        let result = try await db.changeCategories(.clean, in: first, at: editTime + 1)
        let next = try await db.categoryCatalog(for: book)
        #expect(result.removed == 1 && result.moved == 1 && result.protectedDuplicates == 1)
        #expect(next.owners["new-food"] == "daily" && next.records["new-food"] == 1)
        #expect(next.orphans.first?.recordID == "foreign")
    }
}

@Test @MainActor func initializationOnlyFillsEmptyBooksAndUsesExistingQueue() async throws {
    try await withCategories { db, book in
        let first = try await db.categoryCatalog(for: book)
        do {
            _ = try await db.changeCategories(.initialize, in: first, at: editTime)
            Issue.record("分类非空时不能重复初始化")
        } catch CategoryIssue.changed {}
        try await db.apply(
            [
                LocalEdit(
                    .ledgers, id: "empty", changes: ["name": .string("空账本"), "ledgerType": .string("accounting")])
            ], at: editTime)
        try await db.remember(.ledger("empty"))
        let input = try await db.homeInput()
        let empty = try #require(input.selectedBook)
        let catalog = try await db.categoryCatalog(for: empty)
        _ = try await db.changeCategories(.initialize, in: catalog, at: editTime + 1)
        let seeded = try await db.categoryCatalog(for: empty)
        #expect(seeded.categories("expense").count == 49 && seeded.categories("income").count == 7)
        let after = try await db.homeInput()
        #expect(after.queued == input.queued + 56 && after.rows == input.rows)
    }
}

@Test @MainActor func changingCurrentBookRejectsAnOldCategoryAction() async throws {
    try await withCategories { db, book in
        let old = try await db.categoryCatalog(for: book)
        let before = try await db.homeInput()
        try await db.remember(.ledger("trade"))
        do {
            _ = try await db.changeCategories(.removeGroups(["daily"]), in: old, at: editTime)
            Issue.record("切换账本后不得按旧的确认框删除分组")
        } catch CategoryIssue.changed {}
        let after = try await db.homeInput()
        #expect(after.selectedBook?.recordID == "trade")
        #expect(before.groups == after.groups && before.queued == after.queued)
    }
}

@Test @MainActor func invalidHistoricalTypeRollsBackTransferAndQueue() async throws {
    try await withCategories { db, book in
        // Simulate an inconsistent historical book whose expense rows cannot validate as trades.
        try await db.apply(
            [LocalEdit(.ledgers, id: book.recordID, changes: ["ledgerType": .string("trading")])], at: editTime)
        let before = try await db.homeInput()
        let logs = try await db.rows(.operationLogs)
        let ledger = try #require(before.selectedBook)
        let snapshot = try await db.categoryCatalog(for: ledger)
        do {
            _ = try await db.changeCategories(.transfer("food", to: "bus"), in: snapshot, at: editTime + 1)
            Issue.record("转移结果与账本类型不兼容，应整批回滚")
        } catch LedgerFailure.invalidRecord {}
        let after = try await db.homeInput()
        let newLogs = try await db.rows(.operationLogs)
        #expect(after.rows == before.rows && after.categories == before.categories)
        #expect(after.groups == before.groups && after.queued == before.queued && newLogs == logs)
    }
}
