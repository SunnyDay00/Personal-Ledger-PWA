import CryptoKit
import Foundation
import Testing
import UIKit

@testable import LedgerCore
@testable import LedgerUI

@MainActor private func withUnopenedLedger(_ body: @MainActor (LedgerDatabase) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("本机启动不得访问服务器")
            throw LedgerFailure.unavailable
        })
    try await body(db)
}

@Test @MainActor func freshStoreOpensWelcomeDirectly() async throws {
    try await withUnopenedLedger { db in
        let launch = LedgerLaunch(database: db) { nil }
        await launch.startIfNeeded()
        guard case .ready(let home) = launch.phase else {
            Issue.record("全新安装应直接打开欢迎页")
            return
        }
        #expect(home.onboarding?.screen == .intro && home.book == nil)
        let scope = try await db.settingsScope()
        try await db.openNativeStore()
        let again = try await db.settingsScope()
        #expect(scope == again)
        let items = try await db.rows(.syncQueue)
        #expect(items.isEmpty)
    }
}

extension LedgerDatabase {
    fileprivate func createInterruptedState(staged: Bool) throws {
        if staged { try storage.run("UPDATE identity SET staging='old' WHERE singleton=1") }
        try storage.save("old", .ledgers, SourceRecord(id: "book", value: ["id": .string("book")]))
    }

    fileprivate func interruptedStateIntact(staged: Bool) throws -> Bool {
        let old = try storage.records("old", .ledgers)
        let pending = try storage.scalar("SELECT staging FROM identity WHERE singleton=1")
        return old.first?.id == "book" && pending == (staged ? "old" : nil)
    }
}

@Test @MainActor func stagingOrOrphanRecordsPreventEmptyStoreCreation() async throws {
    for staged in [true, false] {
        try await withUnopenedLedger { db in
            try await db.createInterruptedState(staged: staged)
            let launch = LedgerLaunch(database: db) { nil }
            await launch.startIfNeeded()
            guard case .stopped = launch.phase else {
                Issue.record("不完整的本机库必须停止")
                return
            }
            await launch.inspect()
            let active = try await db.isActive()
            let intact = try await db.interruptedStateIntact(staged: staged)
            #expect(!active && intact)
        }
    }
}

@Test @MainActor func coldEntryWaitsForForegroundAndDoesNotSave() async throws {
    try await withShortcutDatabase { db in
        var reads = 0
        let launch = LedgerLaunch(database: db) {
            reads += 1
            return nil
        }
        let url = try #require(
            URL(string: "personalledger://add?ledgerId=trade&ledger=个人生活&amount=25.50&category=餐饮&note=早餐+%2B+咖啡"))
        let before = try await db.rows(.transactions)
        #expect(launch.open(url))
        await launch.startIfNeeded()
        guard case .ready(let home) = launch.phase else {
            Issue.record("等待已激活的账本")
            return
        }
        #expect(reads == 0 && home.routes.entry == nil)
        launch.setActive(true)
        launch.setActive(false)
        launch.setActive(true)
        #expect(reads == 1 && home.entryClipboard == nil)
        let input = try #require(home.entryInput)
        let target = try #require(home.entryTarget)
        let request = try #require(home.routes.entry)
        let draft = EntryDraft(input: input, current: target, type: request.type, prefill: home.entryPrefill)
        #expect(draft.original == nil && draft.ledgerID == "life" && draft.type == .expense)
        #expect(draft.amount.raw == "25.5" && draft.note == "早餐 + 咖啡")
        #expect(draft.categoryID == "food" && !draft.collapsed)
        #expect(!launch.open(url) && reads == 1)
        home.overlay = nil
        #expect(home.entryPrefill == nil && home.entryTarget == nil)
        let after = try await db.rows(.transactions)
        #expect(before == after)
    }
}

@Test @MainActor func warmTradeLinkAndLegacyIconShareOneDraftPath() async throws {
    try await withShortcutDatabase { db in
        let bytes = Data([1, 2, 3])
        let launch = LedgerLaunch(database: db) { bytes }
        launch.setActive(true)
        await launch.startIfNeeded()
        guard case .ready(let home) = launch.phase else {
            Issue.record("未能打开已核对账本")
            return
        }
        // A raw non-ASCII category makes URL(string:) re-escape the existing %25 in note.
        // Exercise the actual two-layer URL received by UIApplication.
        let url = try #require(
            URL(
                string: "personalledger://add?ledger_id=trade&type=income&category=%E5%95%86%E5%93%81"
                    + "&amount=3e2&note=%25E5%258D%2596",
                encodingInvalidCharacters: false)
        )
        #expect(launch.open(url))
        let request = try #require(home.routes.entry)
        let input = try #require(home.entryInput)
        let target = try #require(home.entryTarget)
        let draft = EntryDraft(
            input: input, current: target, type: request.type,
            clipboardImage: home.entryClipboard, prefill: home.entryPrefill)
        #expect(draft.trading && draft.categoryID == "goods" && !draft.choosing && draft.type == .income)
        #expect(draft.note == "卖")
        #expect(draft.amount.raw == "300")
        #expect(draft.photos.first?.bytes == bytes)
        #expect(home.currentLedgerID == "life")
        home.overlay = nil
        #expect(launch.open(UIApplicationShortcutItem(type: "add_transaction", localizedTitle: "记一笔")))
        #expect(home.routes.entry?.type == .expense && home.entryPrefill == nil)
        home.overlay = nil
        let dynamic = HomeQuickAction(id: "a", title: "买入", ledgerID: "trade", type: "expense")
        #expect(launch.open(dynamic.item))
        #expect(home.entryTarget == "trade" && home.entryClipboard == bytes)
    }
}

@Test @MainActor func invalidLinksAndOnboardingNeverReadPasteboard() async throws {
    try await withFirstRun { db, _, _ in
        let launch = LedgerLaunch(database: db) {
            Issue.record("首启或无效链接不能读取剪贴板")
            return nil
        }
        launch.setActive(true)
        for raw in [
            "https://add", "personalledger://address", "personalledger://user@add", "personalledger://add/save",
        ] {
            let url = try #require(URL(string: raw))
            #expect(!launch.open(url))
        }
        let valid = try #require(URL(string: "personalledger://add"))
        #expect(launch.open(valid))
        await launch.startIfNeeded()
        #expect(!launch.open(valid))
        guard case .ready(let home) = launch.phase else {
            Issue.record("应进入欢迎页")
            return
        }
        #expect(home.onboarding != nil && home.routes.entry == nil)
    }
}

@Test @MainActor func unknownTargetsAndWrongTypesAllowManualSelection() async throws {
    try await withShortcutDatabase { db in
        let launch = LedgerLaunch(database: db) { nil }
        launch.setActive(true)
        await launch.startIfNeeded()
        guard case .ready(let home) = launch.phase else {
            Issue.record("未能打开账本")
            return
        }
        let url = try #require(
            URL(
                string:
                    "personalledger://add?ledgerId=gone&amount=-5&type=other&category=工资&note=first&note=second"))
        #expect(launch.open(url))
        let input = try #require(home.entryInput)
        let current = try #require(home.currentLedgerID)
        let entry = try #require(home.routes.entry)
        let draft = EntryDraft(input: input, current: current, type: entry.type, prefill: home.entryPrefill)
        #expect(home.entryTarget == nil && entry.type == .expense && draft.categoryID == nil)
        #expect(draft.note == "first" && draft.amount.raw == "0" && draft.collapsed)
    }
}
