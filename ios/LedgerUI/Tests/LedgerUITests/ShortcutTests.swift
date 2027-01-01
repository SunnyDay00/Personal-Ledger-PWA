import CryptoKit
import Foundation
import Testing
import UIKit

@testable import LedgerCore
@testable import LedgerUI

@MainActor func withShortcutDatabase(_ run: @MainActor (LedgerDatabase) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let db = try LedgerDatabase(
        directory: directory, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("快捷方式不应发起网络请求")
            throw LedgerFailure.unavailable
        })
    let report = try await db.stage(from: HomeReviewSource())
    try await db.activate(report)
    try await run(db)
}

func seedMissingShortcut(_ db: LedgerDatabase) async throws {
    let old: Fields = [
        "id": .string("missing"), "ledgerId": .string("gone"), "title": .string("出差"),
        "type": .string("expense"), "order": .number(0), "future": .bool(true),
    ]
    try await db.apply([LocalEdit(.settings, id: "main", changes: ["homeQuickActions": .records([old])])], at: 1)
}

@Test func shortcutsNormalizeLegacyOrderBeforeLimit() {
    let raw: [LedgerValue] = (0..<6).map { index in
        .object([
            "id": .string(" a\(index) "), "ledgerId": .string(index == 2 ? "   " : " life "),
            "order": .string(index == 4 ? "-1" : "2"), "type": .string(index == 1 ? "income" : "?"),
            "title": .string(" 早餐 "), "updatedAt": .string("4"),
        ])
    }
    let list = LedgerShortcut.list(raw)
    #expect(list.map(\.id) == ["a4", "a0", "a1", "a3"])
    #expect(list.map(\.order) == [0, 1, 2, 3])
    #expect(list.map(\.type) == ["expense", "expense", "income", "expense"])
    #expect(list.allSatisfy { $0.ledgerID == "life" && $0.title == "早餐" && $0.updatedAt == 4 })
}

@Test @MainActor func shortcutsAutomaticAndCustomTitles() async throws {
    try await withShortcutDatabase { db in
        let home = LedgerHomeModel(database: db)
        await home.refresh()
        #expect(home.switchBook("trade"))
        home.select(.settings)
        home.settingsDestination = .shortcuts
        let page = try #require(home.preferences.shortcuts)
        page.open()
        #expect(page.title == "买卖本 买入")
        page.select(type: "income")
        #expect(page.title == "买卖本 卖出")
        page.title = "  工资  "
        page.select(ledgerID: "life")
        #expect(page.title == "  工资  ")
        await page.save()
        let first = try #require(page.actions.first)
        #expect(first.title == "工资" && !page.presenting)
        page.open(first)
        page.title = "  "
        page.select(type: "expense")
        #expect(page.title == "个人生活 支出")
        page.title = "\n"
        await page.save()
        #expect(page.actions.first?.id == first.id && page.actions.first?.title == "个人生活 支出")
        page.open()
        home.settingsDestination = nil
        #expect(home.preferences.shortcuts == nil && !page.presenting)
        await page.save()
        #expect(home.input?.shortcutCount == 1)
    }
}

@Test @MainActor func shortcutsReorderRemoveAndRefuseFifth() async throws {
    try await withShortcutDatabase { db in
        var snapshot: [LedgerShortcut] = []
        for name in ["甲", "乙", "丙", "丁"] {
            try await db.changeShortcuts(
                .save(id: nil, title: name, ledgerID: "life", type: "expense"), expected: snapshot, at: 10)
            snapshot = try await db.homeInput().shortcuts
        }
        let first = try #require(snapshot.first)
        do {
            try await db.changeShortcuts(
                .save(id: nil, title: "戊", ledgerID: "life", type: "income"), expected: snapshot, at: 20)
            Issue.record("不应保存第五项")
        } catch let error as ShortcutIssue { #expect(error == .limit) }
        try await db.changeShortcuts(.move(id: first.id, delta: 1), expected: snapshot, at: 20)
        let moved = try await db.homeInput().shortcuts
        #expect(moved.map(\.title) == ["乙", "甲", "丙", "丁"])
        #expect(moved.allSatisfy { $0.updatedAt == 20 })
        try await db.changeShortcuts(.delete(id: first.id), expected: moved, at: 30)
        let remaining = try await db.homeInput().shortcuts
        #expect(remaining.map(\.order) == [0, 1, 2])
        #expect(remaining.map(\.title) == ["乙", "丙", "丁"])
        #expect(remaining.allSatisfy { $0.updatedAt == 20 })
    }
}

@Test @MainActor func shortcutsRepairMissingBookKeepsUnknownFieldsAndWireFormat() async throws {
    try await withShortcutDatabase { db in
        try await seedMissingShortcut(db)
        let home = LedgerHomeModel(database: db)
        await home.refresh()
        home.select(.settings)
        home.settingsDestination = .shortcuts
        let page = try #require(home.preferences.shortcuts)
        let action = try #require(page.actions.first)
        #expect(page.actions.count == 1 && home.homeMenu == [])
        page.open(action)
        await page.save()
        #expect(page.presenting && home.errorMessage == "请选择账本")
        home.errorMessage = nil
        page.select(ledgerID: "life")
        await page.save()
        #expect(home.homeMenu?.first?.title == "出差")
        let settings = try await db.localSettings()
        let row = try #require(settings["homeQuickActions"]?.array?.first?.object)
        #expect(row["future"] == .bool(true) && row["ledgerId"] == .string("life"))
        #expect(settings["budget"]?.object != nil)
        let wire = try CloudFormat.wire(
            ["key": .string("main"), "value": .object(settings)], table: .settings, revision: 50)
        #expect(wire["data"]?.object?["homeQuickActions"] == settings["homeQuickActions"])
        let log = try await db.rows(.operationLogs)
        #expect(log.isEmpty)
    }
}

@Test @MainActor func shortcutsStaleConfirmationAndFailedMoveLeaveQueueUntouched() async throws {
    try await withShortcutDatabase { db in
        try await seedMissingShortcut(db)
        let old = try await db.homeInput().shortcuts
        try await db.changeShortcuts(
            .save(id: "missing", title: "已更新", ledgerID: "trade", type: "income"), expected: old, at: 2)
        let current = try await db.homeInput().shortcuts
        let before = try await db.rows(.syncQueue)
        for (change, snapshot) in [
            (ShortcutChange.delete(id: "missing"), old), (.move(id: "missing", delta: -1), current),
            (.save(id: "missing", title: "旧表单", ledgerID: "life", type: "income"), old),
        ] {
            do {
                try await db.changeShortcuts(change, expected: snapshot, at: 3)
                Issue.record("不应覆盖已更新的快捷方式")
            } catch let error as ShortcutIssue { #expect(error == .changed) }
        }
        let after = try await db.rows(.syncQueue)
        let final = try await db.homeInput().shortcuts
        #expect(after == before && final == current)
    }
}

@Test @MainActor func shortcutsDamagedListIsNeverTruncatedOnSave() async throws {
    try await withShortcutDatabase { db in
        let row: Fields = ["id": .string("duplicate"), "ledgerId": .string("life")]
        for raw in [LedgerValue.records([row, row]), .array([.object(row), .null]), .string("legacy")] {
            try await db.apply([LocalEdit(.settings, id: "main", changes: ["homeQuickActions": raw])], at: 1)
            let input = try await db.homeInput()
            let list = input.shortcuts
            #expect(HomeQuickAction.menu(input).count <= 1)
            do {
                try await db.changeShortcuts(.delete(id: "duplicate"), expected: list, at: 2)
                Issue.record("异常数据不应被覆盖")
            } catch let issue as ShortcutIssue { #expect(issue == .invalid) }
            let settings = try await db.localSettings()
            #expect(settings["homeQuickActions"] == raw)
        }
    }
}

@Test @MainActor func shortcutsColdAndWarmLaunchUseOriginalBookWithoutChangingHome() async throws {
    try await withShortcutDatabase { db in
        try await db.changeShortcuts(
            .save(id: nil, title: "卖货", ledgerID: "trade", type: "income"), expected: [], at: 1)
        let input = try await db.homeInput()
        let action = try #require(HomeQuickAction.menu(input).first)
        let item = action.item
        #expect(item.type == "home_quick_action:" + action.id)
        #expect(item.userInfo?["ledgerId"] as? String == "trade")
        let home = LedgerHomeModel(database: db)
        let image = Data([1, 2, 3])
        #expect(home.handleShortcut(item, clipboard: image))
        #expect(home.routes.entry == nil)
        await home.refresh()
        #expect(home.currentLedgerID == "life" && home.entryTarget == "trade")
        #expect(home.routes.entry?.type == .income && home.entryClipboard == image)
        let plain = UIApplicationShortcutItem(type: "add_transaction", localizedTitle: "记一笔")
        #expect(!home.handleShortcut(plain))
        home.overlay = nil
        await home.refresh()
        #expect(home.routes.entry == nil)
        #expect(home.handleShortcut(plain))
        #expect(home.routes.entry?.type == .expense && home.entryTarget == nil && home.entryClipboard == nil)
        home.clearSession()
        #expect(home.homeMenu == [] && !home.handleShortcut(item))
    }
}

@Test @MainActor func shortcutsMenuHidesDeletedBooksAndRejectsUnknownCommands() async throws {
    try await withShortcutDatabase { db in
        var input = try await db.homeInput()
        input.shortcuts = LedgerShortcut.list([
            .object(["id": .string("a"), "ledgerId": .string("life"), "title": .string(" ")]),
            .object(["id": .string("b"), "ledgerId": .string("trade")]),
        ])
        input.books = input.books.map { book in
            book.recordID == "trade" ? book.merging(["isDeleted": .bool(true)]) { _, new in new } : book
        }
        #expect(HomeQuickAction.menu(input).map(\.title) == ["记一笔"])
        input.settings["isFirstRun"] = .bool(true)
        #expect(HomeQuickAction.menu(input).isEmpty)
        let home = LedgerHomeModel(database: db)
        await home.refresh()
        for command in ["unknown", "home_quick_action:a"] {
            let item = UIApplicationShortcutItem(type: command, localizedTitle: "失效")
            #expect(!home.handleShortcut(item))
        }
        let old = HomeQuickAction(id: "a", title: "旧入口", ledgerID: "gone", type: "income")
        #expect(home.handleShortcut(old.item))
        #expect(home.entryTarget == nil && home.routes.entry?.type == .income)
    }
}
