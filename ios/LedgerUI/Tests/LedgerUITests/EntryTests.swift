import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

@Test func keypadMathAndEditing() throws {
    var amount = EntryAmount()
    for key in ["0", "2", "+", "3", "-", "*", "4", "/", "2"] { amount.press(key) }
    #expect(amount.display == "2+3×4÷2")
    #expect(try amount.result() == 8)
    amount.press("backspace")
    #expect(throws: EntryAmount.Failure.invalid) { try amount.result() }
    amount.press("0")
    #expect(throws: EntryAmount.Failure.divisionByZero) { try amount.result() }
    #expect(try EntryAmount.evaluate("100/3*3") == 100)
    #expect(try EntryAmount.evaluate("0.1 + 0.2") == Decimal(3) / 10)
    #expect(try EntryAmount.evaluate("1.005") == Decimal(101) / 100)
    #expect(try EntryAmount.evaluate("1-2.005") == -1)
    #expect(throws: EntryAmount.Failure.invalid) { try EntryAmount.evaluate("2.") }
    #expect(EntryAmount(12000).display == "12,000")
}

@Test @MainActor func groupedEntryAndReturnToSearch() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try HomeReviewSource()
    let model = try await source.makeModel(directory: directory)
    var input = try #require(model.input)
    model.beginEntry(.expense, ledgerID: "life", clipboard: source.icon)
    #expect(model.routes.entry?.type == .expense)
    #expect(model.entryClipboard == source.icon && model.routes.hidesBar)
    var draft = EntryDraft(input: input, current: "life", type: .expense, clipboardImage: model.entryClipboard)
    #expect(draft.collapsed && draft.selected == nil && draft.columns == 5 && draft.expanded.isEmpty)
    #expect(draft.sections.groups.first?.members.map(\.recordID) == ["food", "bus"])
    draft.choose(try #require(draft.categories.first))
    #expect(!draft.collapsed && draft.photos.count == 1)
    draft.changeType(.income)
    #expect(draft.collapsed && draft.selected == nil && draft.categories.map(\.recordID) == ["work"])
    model.overlay = nil
    #expect(model.entryClipboard == nil && model.entryTarget == nil)
    input.settings["categoryGroupVisibility"] = .object(["daily": .bool(false)])
    let ungrouped = EntryDraft(input: input, current: "life", type: .expense)
    #expect(ungrouped.sections.others.map(\.recordID) == ["food", "bus"])
    let original = try #require(input.rows.first { $0.recordID == "coffee" })
    #expect(model.switchBook("trade"))
    model.overlay = .search
    model.overlay = .edit(original)
    #expect(model.routes.searchCovered && model.routes.entry?.original != nil)
    var current = EntryDraft(input: input, current: "trade", type: .income, original: original)
    #expect(current.ledgerID == "life" && !current.trading && current.type == .expense)
    #expect(current.amount.raw == "12.5" && !current.collapsed)
    current.note = "早咖啡"
    current.photos[0].failed = true
    let request = try current.saveRequest(rate: nil)
    #expect(request.fields["attachments"] == original["attachments"])
    try await model.saveFromEntry(request)
    #expect(model.routes.searchVisible && !model.routes.searchCovered && model.currentLedgerID == "trade")
    let updated = try #require(model.input?.rows.first { $0.recordID == "coffee" })
    #expect(updated["note"] == .string("早咖啡") && updated["createdAt"] == original["createdAt"])
    #expect(model.settings["categoryNotes"]?.object?["food"]?.array == [.string("早咖啡")])
    do {
        try await model.saveFromEntry(request)
        Issue.record("不应覆盖在打开编辑后已修改的记录")
    } catch EntryFailure.changed {}
}

@Test @MainActor func imageWriteRollbackAndExplicitRemoval() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = try HomeReviewSource()
    let db = try LedgerDatabase(directory: directory, testKey: SymmetricKey(size: .bits256))
    let report = try await db.stage(from: source)
    try await db.activate(report)
    let before = try await db.homeInput()
    var entry = EntryDraft(input: before, current: "life", type: .expense, clipboardImage: source.icon)
    entry.choose(try #require(entry.categories.first))
    entry.press("7")
    entry.note = "测试"
    let key = try #require(entry.photos.first?.id)
    let save = try entry.saveRequest(rate: nil)
    var invalid = save.fields
    invalid["type"] = .string("income")
    do {
        try await db.saveEntry(
            EntrySave(id: entry.id, original: nil, fields: invalid, newImages: save.newImages), at: entry.date.ms)
        Issue.record("收入记录不能使用支出分类")
    } catch LedgerFailure.invalidRecord {}
    let rolledBack = try await db.homeInput()
    let orphan = try await db.image(key: key)
    #expect(orphan == nil && rolledBack.queued == before.queued && rolledBack.rows == before.rows)
    #expect(rolledBack.settings["categoryNotes"] == before.settings["categoryNotes"])
    try await db.saveEntry(save, at: entry.date.ms)
    let written = try await db.homeInput()
    let loaded = try await db.image(key: key)
    #expect(loaded == source.icon && written.queued == before.queued + 2)
    let row = try #require(written.rows.first { $0.recordID == entry.id })
    var edit = EntryDraft(input: written, current: "life", type: .expense, original: row)
    edit.removePhoto(key)
    let remove = try edit.saveRequest(rate: nil)
    do {
        try await db.saveEntry(
            EntrySave(id: entry.id, original: row, fields: remove.fields), at: entry.date.ms + 1)
        Issue.record("未确认移除图片时应拒绝保存")
    } catch EntryFailure.invalidAttachment {}
    try await db.saveEntry(remove, at: entry.date.ms + 2)
    let removed = try await db.image(key: key)
    #expect(removed == nil)
}

@Test @MainActor func saleKeepsCostAndBookedRate() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try await HomeReviewSource().makeModel(directory: directory)
    let input = try #require(model.input)
    let sale = try #require(input.rows.first { $0.recordID == "sale" })
    let edit = EntryDraft(input: input, current: "life", type: .expense, original: sale)
    #expect(edit.inventory == 2 && edit.units == 1 && edit.sellCost == 101)
    #expect(edit.preview?.amount == Decimal(1274) / 10)
    let save = try edit.saveRequest(rate: edit.rate)
    #expect(save.fields["tradeAllocations"] == sale["tradeAllocations"])
    try await model.saveFromEntry(save)
    var fx = sale
    fx["currencyCode"] = .string("USD")
    fx["exchangeRateToCny"] = .number(7)
    fx["exchangeRateUpdatedAt"] = .number(1000)
    fx["originalGrossAmount"] = .number(20)
    var foreign = EntryDraft(input: input, current: "life", type: .income, original: fx)
    foreign.previewRates["USD"] = EntryRate(cny: 8)
    let edited = try foreign.saveRequest(rate: foreign.rate)
    #expect(edited.fields["exchangeRateUpdatedAt"] == .number(1000))
    #expect(edited.fields["tradeGrossAmount"] == .number(140))
    #expect(edited.fields["tradeFeeAmount"] == .number(Decimal(28) / 10))
    #expect(EntryRate.from(["rates": .object(["USD": .number(Decimal(1) / 8)])], currency: "USD")?.cny == 8)
}

@Test func cardKeyAllocationAndValidation() throws {
    let category: Fields = [
        "id": .string("key"), "type": .string("trade"), "ledgerId": .string("t"),
        "tradeItemType": .string("cardKey"),
    ]
    var input = HomeInput(
        books: [["id": .string("t"), "ledgerType": .string("trading")]], categories: [category], rows: [])
    var buy = EntryDraft(input: input, current: "t", type: .expense, now: Date(ms: 10))
    buy.choose(category)
    buy.press("5")
    buy.field = .quantity
    buy.press("backspace")
    buy.press("2")
    buy.press(".")
    #expect(buy.quantity == "2")
    try buy.pasteCards("演示甲\n演示甲", from: 0)
    #expect(throws: EntryMessage.self) { try buy.saveRequest(rate: buy.rate) }
    try buy.pasteCards("演示乙", from: 1)
    var purchase = try buy.saveRequest(rate: buy.rate).fields
    purchase["id"] = .string(buy.id)
    input.rows = [purchase]
    var sell = EntryDraft(input: input, current: "t", type: .income, now: Date(ms: 20))
    sell.choose(category)
    sell.press("8")
    #expect(sell.selectedCards.map(\.card.value) == ["演示甲"])
    sell.setBatch(true)
    let lot = try #require(sell.available.first)
    sell.setAllocation(lot, 9)
    #expect(sell.quantity == "2" && sell.sellCost == 10)
    let result = try sell.saveRequest(rate: sell.rate)
    #expect(result.fields["tradeKeyAllocations"]?.array?.count == 2)
    var saved = result.fields
    saved["id"] = .string(sell.id)
    input.rows.append(saved)
    let next = EntryDraft(input: input, current: "t", type: .income)
    #expect(next.stock(category) == 0)
    var duplicate = saved
    duplicate["id"] = .string("duplicate")
    let inventory = try LedgerMath.inventory(input.rows + [duplicate], ledgerID: "t")
    #expect(!inventory.missing.isEmpty)
}
