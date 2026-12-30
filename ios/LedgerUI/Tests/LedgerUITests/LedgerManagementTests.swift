import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

private let changeTime: Int64 = 1_800_000_000_000

@MainActor private func managementDatabase(_ folder: URL, key: SymmetricKey) async throws -> LedgerDatabase {
    let db = try LedgerDatabase(directory: folder, testKey: key)
    let source = try HomeReviewSource()
    let report = try await db.stage(from: source)
    try await db.activate(report)
    return db
}

@Test func ledgerTotalsIgnoreDatesOrphansAndTombstones() throws {
    let account: Fields = [
        "id": .string("A"), "name": .string("家庭"), "displayCurrency": .string("USD"),
        "createdAt": .number(1_704_067_200_000),
    ]
    let trade: Fields = ["id": .string("B"), "ledgerType": .string("trading")]
    let removed: Fields = ["id": .string("C"), "isDeleted": .bool(true)]
    let old: Fields = [
        "ledgerId": .string("A"), "type": .string("income"), "date": .number(1), "amount": .number(75),
    ]
    let recent: Fields = [
        "ledgerId": .string("A"), "type": .string("expense"), "date": .number(1_704_067_200_000),
        "amount": .number(25),
    ]
    var deleted = recent
    deleted["isDeleted"] = .bool(true)
    var orphan = old
    orphan["ledgerId"] = .string("missing")
    var data = HomeInput(books: [account, trade, removed], categories: [], rows: [recent, deleted, orphan, old])
    let cards = LedgerCardData.list(data)
    #expect(cards.map(\.id) == ["A", "B"])
    let life = try #require(cards.first)
    #expect(life.initial == "家" && life.kindLabel == "记账本")
    #expect(life.creationDate(zone: .gmt) == "2024年01月01日")
    #expect(life.totals == LedgerTotals(income: 75, expense: 25, incomeCount: 1, expenseCount: 1))
    #expect(life.currency == "USD" && life.money.code == "CNY")
    let empty = try #require(cards.last)
    #expect(empty.totals == LedgerTotals())
    #expect(empty.incomeLabel == "总卖出" && empty.expenseLabel == "总买入")
    data.preferences["personal-ledger-exchange-rates:CNY"] = #"{"rates":{"USD":0.14}}"#
    let converted = try #require(LedgerCardData.list(data).first)
    #expect(converted.totals.balance == 50)
    #expect(converted.balanceLabel == LedgerMoney.format(7, code: "USD"))
    data.books = []
    #expect(LedgerCardData.list(data).isEmpty)
}

@Test @MainActor func ledgerCreationSeedsCategoriesAndRestoresSelection() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let key = SymmetricKey(size: .bits256)
    let db = try await managementDatabase(folder, key: key)
    let before = try await db.homeInput()
    do {
        _ = try await db.createLedger(name: " \n ", kind: .accounting, currency: "CNY", at: changeTime)
        Issue.record("不能保存空白名称")
    } catch LedgerManagementError.invalidName {}
    do {
        _ = try await db.createLedger(name: "家庭", kind: .accounting, currency: "ZZZ", at: changeTime)
        Issue.record("不能保存未知显示货币")
    } catch LedgerManagementError.invalidCurrency {}
    let account = try await db.createLedger(name: " 家庭 \n", kind: .accounting, currency: "USD", at: changeTime)
    let next = try await db.homeInput()
    let book = try #require(next.selectedBook)
    #expect(book.recordID == account && book["name"] == .string("家庭"))
    #expect(book["themeColor"] == .string("#007AFF") && book["displayCurrency"] == .string("USD"))
    let categories = next.categories.filter { $0["ledgerId"] == .string(account) }
    #expect(categories.filter { $0["type"] == .string("expense") }.count == 49)
    #expect(categories.filter { $0["type"] == .string("income") }.count == 7)
    #expect(categories.first?["name"] == .string("餐饮") && categories.last?["name"] == .string("其他收入"))
    #expect(next.queued == before.queued + 57 && next.rows == before.rows)
    let trade = try await db.createLedger(name: "店铺", kind: .trading, currency: "EUR", at: changeTime + 1)
    let reopened = try LedgerDatabase(directory: folder, testKey: key)
    let after = try await reopened.homeInput()
    #expect(after.selectedBook?.recordID == trade && after.queued == before.queued + 61)
    let goods = after.categories.filter { $0["ledgerId"] == .string(trade) }
    #expect(goods.compactMap { $0["name"]?.string } == ["商品", "原料", "其他"])
    for item in goods {
        #expect(item["tradeItemType"] == .string("normal"))
        #expect(item["buyCurrency"] == .string("CNY") && item["sellCurrency"] == .string("CNY"))
        #expect(item["buyFeeRate"] == .number(0) && item["sellFeeRate"] == .number(0))
    }
    let logs = try await reopened.rows(.operationLogs)
    #expect(logs.count == 2)
}

@Test @MainActor func ledgerRemovalProtectsSelectionAndPreservesAttachments() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try await managementDatabase(folder, key: SymmetricKey(size: .bits256))
    let input = try await db.homeInput()
    let life = try #require(input.books.first { $0.recordID == "life" })
    let trade = try #require(input.books.first { $0.recordID == "trade" })
    let selection = LedgerRemoval(ledger: life, transactions: input.rows)
    do {
        try await db.deleteInactiveLedger(selection, currentID: "life", at: changeTime)
        Issue.record("当前账本应受保护")
    } catch LedgerManagementError.currentLedger {}
    do {
        try await db.deleteInactiveLedger(selection, currentID: "trade", at: changeTime)
        Issue.record("不能用已过时的当前账本绕过保护")
    } catch LedgerFailure.sourceChanged {}
    try await db.remember(.ledger("trade"))
    let original = try await db.image(key: "review-icon")
    try await db.deleteInactiveLedger(selection, currentID: "trade", at: changeTime)
    let after = try await db.homeInput()
    #expect(after.books == [trade] && after.selectedBook == trade)
    #expect(after.rows == input.rows.filter { $0["ledgerId"] == .string("trade") })
    #expect(after.categories == input.categories && after.groups == input.groups)
    let image = try await db.image(key: "review-icon")
    #expect(original != nil && original == image)
    let archived = try await db.rows(.transactions).filter { !$0.isLive }
    #expect(Set(archived.map(\.recordID)) == ["coffee", "travel", "salary"])
    let queue = try await db.rows(.syncQueue)
    #expect(
        Set(queue.map(\.recordID)) == [
            "ledger:life", "transaction:coffee", "transaction:travel", "transaction:salary",
        ])
    #expect(queue.allSatisfy { $0["operation"] == .string("delete") })
    let logs = try await db.rows(.operationLogs)
    #expect(logs.count == 1 && logs.first?["targetId"] == .string("life"))
    do {
        let last = LedgerRemoval(ledger: trade, transactions: after.rows)
        try await db.deleteInactiveLedger(last, currentID: "trade", at: changeTime + 1)
        Issue.record("至少保留一个账本")
    } catch LedgerManagementError.lastLedger {}
}

@Test @MainActor func ledgerRemovalRechecksRowsAtConfirmation() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try await managementDatabase(folder, key: SymmetricKey(size: .bits256))
    let input = try await db.homeInput()
    let trade = try #require(input.books.first { $0.recordID == "trade" })
    let request = LedgerRemoval(ledger: trade, transactions: input.rows)
    let edit = LocalEdit(.transactions, id: "sale", changes: ["note": .string("新备注")])
    try await db.apply([edit], at: changeTime)
    let before = try await db.homeInput()
    do {
        try await db.deleteInactiveLedger(request, currentID: "life", at: changeTime + 1)
        Issue.record("确认期间发生的编辑应中止删除")
    } catch LedgerFailure.sourceChanged {}
    let after = try await db.homeInput()
    #expect(after.books == before.books && after.rows == before.rows && after.queued == before.queued)
    let confirmed = LedgerRemoval(ledger: trade, transactions: after.rows)
    try await db.deleteInactiveLedger(confirmed, currentID: "life", at: changeTime + 2)
    let final = try await db.homeInput()
    #expect(final.books.map(\.recordID) == ["life"] && final.queued == 3)
}

@Test @MainActor func ledgerFormAndSwitchKeepTheCurrentTab() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await HomeReviewSource().makeModel(directory: folder)
    model.select(.ledgers)
    model.ledgerDraft = LedgerDraft(expanded: true, name: " \n")
    #expect(!model.ledgerDraft.canAdd)
    model.ledgerDraft = LedgerDraft(expanded: true, name: "家庭账本", kind: .trading, currency: "USD")
    model.ledgerDraft.expanded = false
    #expect(model.ledgerDraft.name == "家庭账本")
    model.ledgerDraft.expanded = true
    await model.addLedger()
    let created = try #require(model.input?.books.last)
    #expect(model.currentLedgerID == created.recordID && model.tab == .ledgers)
    #expect(model.ledgerDraft == LedgerDraft())
    let protected = model.removalRequest(for: created)
    #expect(protected == nil)
    let switched = model.switchBook("trade") && model.switchBook("life")
    #expect(switched && model.tab == .ledgers)
    let request = try #require(model.removalRequest(for: created))
    await model.removeLedger(request)
    #expect(model.input?.preferences["lastLedgerId"] == "life")
    #expect(model.input?.books.map(\.recordID) == ["life", "trade"])
    #expect(model.errorMessage == nil)
    model.ledgerDraft = LedgerDraft(expanded: true, name: "临时")
    model.select(.home)
    #expect(model.ledgerDraft == LedgerDraft())
}
