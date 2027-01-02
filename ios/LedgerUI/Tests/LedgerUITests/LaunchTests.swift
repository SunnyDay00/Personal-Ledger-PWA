import CryptoKit
import Foundation
import Testing
import UIKit

@testable import LedgerCore
@testable import LedgerUI

@MainActor private final class OriginProbe: LegacySource {
    var snapshot = Inventory(sources: [], preferences: [:], emptyOrigin: true)
    var reads = 0
    func inventory() async throws -> Inventory {
        reads += 1
        return snapshot
    }
    func page(source: String, table: String, after: String?) async throws -> [SourceRecord] {
        throw LedgerFailure.invalidRecord
    }
    func chunk(source: String, table: String, id: String, offset: Int) async throws -> Data {
        throw LedgerFailure.invalidRecord
    }
}

@MainActor private func withUnopenedLedger(_ body: @MainActor (LedgerDatabase) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("迁移不得访问服务器")
            throw LedgerFailure.unavailable
        })
    try await body(db)
}

@Test @MainActor func emptyOriginRequiresCurrentConfirmationAndASecondRead() async throws {
    try await withUnopenedLedger { db in
        let probe = OriginProbe()
        guard case .confirmNew(let first) = try await db.inspectInstallation(from: probe) else {
            Issue.record("没有显示新装确认")
            return
        }
        let active = try await db.isActive()
        #expect(!active)
        probe.snapshot = Inventory(sources: [], preferences: ["lastLedgerId": "old"])
        do {
            try await db.confirmNewInstallation(first, from: probe)
            Issue.record("出现旧数据痕迹后不得初始化")
        } catch LedgerFailure.sourceChanged {}
        do {
            _ = try await db.inspectInstallation(from: probe)
            Issue.record("残留偏好不能视为新装")
        } catch LedgerFailure.noConfirmedSource {}
        probe.snapshot = Inventory(sources: [], preferences: [:], emptyOrigin: true)
        guard case .confirmNew(let second) = try await db.inspectInstallation(from: probe) else {
            Issue.record("应重新确认新装")
            return
        }
        do {
            try await db.confirmNewInstallation(first, from: probe)
            Issue.record("过时的确认不能生效")
        } catch LedgerFailure.sourceChanged {}
        try await db.confirmNewInstallation(second, from: probe)
        let reads = probe.reads
        guard case .active = try await db.inspectInstallation(from: probe) else {
            Issue.record("已激活的本机数据集优先")
            return
        }
        #expect(reads == probe.reads)
        let settings = try await db.localSettings()
        #expect(settings["isFirstRun"] == .bool(true))
    }
}

@Test @MainActor func stagedUpgradeBlocksNewInstallAndRequiresItsOwnReport() async throws {
    try await withUnopenedLedger { db in
        let old = try HomeReviewSource()
        guard case .review(let first) = try await db.inspectInstallation(from: old) else {
            Issue.record("需展示迁移核对")
            return
        }
        #expect(first.counts["ledgers"] == 2)
        let active = try await db.isActive()
        #expect(!active)
        do {
            _ = try await db.inspectInstallation(from: OriginProbe())
            Issue.record("暂存副本存在时不得初始化")
        } catch LedgerFailure.incomplete {}
        guard case .review(let next) = try await db.inspectInstallation(from: old) else {
            Issue.record("应能重新检查待激活副本")
            return
        }
        do {
            try await db.activate(first)
            Issue.record("过时的核对报告不能激活")
        } catch LedgerFailure.incomplete {}
        try await db.activate(next)
        let books = try await db.rows(.ledgers)
        #expect(books.count == 2)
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
