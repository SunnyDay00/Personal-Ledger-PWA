import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

private let csvTime: Int64 = 1_791_691_200_000

@MainActor private func withBooks(_ body: @MainActor (LedgerDatabase, HomeInput) async throws -> Void) async throws
{
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("账本管理不应主动发起网络请求")
            throw LedgerFailure.unavailable
        })
    let report = try await db.stage(from: HomeReviewSource())
    try await db.activate(report)
    let input = try await db.homeInput()
    try await body(db, input)
}

@Test @MainActor func settingsEditHonorsRevisionAndTypeLock() async throws {
    try await withBooks { db, before in
        let life = try #require(before.selectedBook)
        var form = LedgerEditor(life)
        form.kind = .trading
        do {
            try await db.saveLedgerFromSettings(form, at: csvTime)
            Issue.record("有记录的账本不能更改类型")
        } catch LedgerManagementError.lockedType {}
        form.kind = .accounting
        form.name = " 家庭 "
        form.currency = "EUR"
        form.theme = "#FF9500"
        try await db.saveLedgerFromSettings(form, at: csvTime)
        let saved = try await db.homeInput()
        #expect(saved.selectedBook?.recordID == "life")
        #expect(saved.selectedBook?["name"] == .string(" 家庭 "))
        #expect(saved.selectedBook?["themeColor"] == .string("#FF9500"))
        #expect(saved.selectedBook?["displayCurrency"] == .string("EUR"))
        #expect(saved.rows == before.rows && saved.categories == before.categories)
        do {
            try await db.saveLedgerFromSettings(form, at: csvTime + 1)
            Issue.record("已过期的编辑表单应被拒绝")
        } catch LedgerFailure.sourceChanged {}
        var create = LedgerEditor()
        create.name = "新账本"
        create.theme = "#34C759"
        create.kind = .trading
        let id = try await db.saveLedgerFromSettings(create, at: csvTime + 2)
        let new = try await db.homeInput()
        #expect(new.selectedBook?.recordID == id && new.selectedBook?["themeColor"] == .string("#34C759"))
        #expect(new.categories.filter { $0["ledgerId"] == .string(id) }.count == 3)
    }
}

@Test @MainActor func deletionFromSettingsSwitchesToFirstSurvivor() async throws {
    try await withBooks { db, before in
        let life = try #require(before.selectedBook)
        let request = LedgerRemoval(ledger: life, transactions: before.rows)
        do {
            try await db.deleteInactiveLedger(request, currentID: "life", at: csvTime)
            Issue.record("底栏不能删当前账本")
        } catch LedgerManagementError.currentLedger {}
        try await db.deleteLedgerFromSettings(request, currentID: "life", firstRemainingID: "trade", at: csvTime)
        let after = try await db.homeInput()
        #expect(after.selectedBook?.recordID == "trade" && after.books.count == 1)
        #expect(after.rows.count == 2 && after.categories == before.categories)
        let all = try await db.rows(.transactions)
        #expect(all.filter { !$0.isLive }.count == 3)
        let last = try #require(after.selectedBook)
        do {
            try await db.deleteLedgerFromSettings(
                LedgerRemoval(ledger: last, transactions: after.rows),
                currentID: "trade", firstRemainingID: "life", at: csvTime + 1)
            Issue.record("应保留最后一本")
        } catch LedgerManagementError.lastLedger {}
    }
}

@Test @MainActor func exportDayFilterRetainsBOMAndDoesNotOverwriteExisting() async throws {
    try await withBooks { db, before in
        let life = try #require(before.selectedBook)
        let day = "2026-10-11"
        let file = try await db.exportLedgerCSV(life, start: day, end: day, at: csvTime, zone: .gmt)
        #expect(file.filename == "个人生活_20261011_0400.csv" && file.count == 1)
        #expect(file.data.starts(with: [0xef, 0xbb, 0xbf]))
        let data = try BackupCSV.decode(file.data)
        #expect(data.first?["id"] == .string("coffee"))
        #expect(data.first?["attachments"]?.array == [.string("review-icon")])
        let result = try await db.importLedgerCSV(file.data, into: life, at: csvTime + 1)
        #expect(result.added == 0 && result.skipped == 1 && result.categories == 0)
        do {
            _ = try await db.exportLedgerCSV(life, start: "2026-10-12", end: "", at: csvTime + 2, zone: .gmt)
            Issue.record("没有流水时不能覆盖上一次成功的筛选")
        } catch LedgerFileError.noRecords {}
        let after = try await db.homeInput()
        #expect(after.rows == before.rows && after.queued == before.queued + 1)
        #expect(after.settings["exportStartDate"] == .string(day))
        #expect(after.settings["exportEndDate"] == .string(day))
    }
}

@Test @MainActor func tradeTransferRewritesLotIDsAndIsRepeatable() async throws {
    try await withBooks { db, before in
        let trade = try #require(before.books.first { $0.recordID == "trade" })
        let csv = try await db.exportLedgerCSV(trade, start: "", end: "", at: csvTime)
        let id = try await db.createLedger(name: "副本", kind: .trading, currency: "CNY", at: csvTime + 1)
        let created = try await db.homeInput()
        let target = try #require(created.selectedBook)
        let first = try await db.importLedgerCSV(csv.data, into: target, at: csvTime + 2)
        let second = try await db.importLedgerCSV(csv.data, into: target, at: csvTime + 3)
        #expect(first.added == 2 && first.categories == 0)
        #expect(second.added == 0 && second.skipped == 2)
        let after = try await db.homeInput()
        #expect(after.rows.filter { $0["ledgerId"] != .string(id) } == before.rows)
        let copy = after.rows.filter { $0["ledgerId"] == .string(id) }
        let buy = try #require(copy.first { $0["tradeAction"] == .string("buy") })
        let sale = try #require(copy.first { $0["tradeAction"] == .string("sell") })
        #expect(buy.recordID != "buy" && sale.recordID != "sale")
        #expect(sale["tradeAllocations"]?.array?.first?.object?["buyTransactionId"] == buy["id"])
        #expect(sale["amount"] == .number(127.4) && buy["amount"] == .number(202))
        let stock = try LedgerMath.inventory(copy, ledgerID: id)
        #expect(stock.missing.isEmpty)
    }
}

@Test @MainActor func badSaleRollsBackCategoriesNotesLogsAndQueue() async throws {
    try await withBooks { db, before in
        let trade = try #require(before.books.first { $0.recordID == "trade" })
        let csv = Data(
            "id,ledgerId,amount,type,categoryId,date,note,createdAt,updatedAt\norphan,,9,income,新商品,1720000000000,出库,1,1"
                .utf8)
        let logs = try await db.rows(.operationLogs)
        do {
            _ = try await db.importLedgerCSV(csv, into: trade, at: csvTime)
            Issue.record("库存不足应整批回滚")
        } catch LedgerFailure.incompleteInventory {}
        let after = try await db.homeInput()
        let newLogs = try await db.rows(.operationLogs)
        #expect(after.queued == before.queued && after.settings == before.settings)
        #expect(after.rows == before.rows && after.categories == before.categories && logs == newLogs)
    }
}

@Test @MainActor func csvEncodingsAndCategoryNotes() async throws {
    try await withBooks { db, before in
        let book = try #require(before.selectedBook)
        let text =
            "Time;Category;Amount;Type;Note;id;dateTs;isDeleted\r\n;茶;15;支出;\"下午,\"\"茶\"\"\n第二行\";tea;1791691200000;0\r\n;茶;8;支出;;gone;1791691200000;1"
        for (marker, encoding) in [
            (Data([0xff, 0xfe]), String.Encoding.utf16LittleEndian),
            (Data([0xfe, 0xff]), String.Encoding.utf16BigEndian),
        ] {
            let bytes = try #require(text.data(using: encoding))
            let parsed = try BackupCSV.forImport(marker + bytes, ledgerID: "life")
            #expect(parsed.count == 2 && parsed.first?.transaction["note"] == .string("下午,\"茶\"\n第二行"))
        }
        let result = try await db.importLedgerCSV(Data(text.utf8), into: book, at: csvTime)
        #expect(result.categories == 1 && result.added == 1 && result.skipped == 1)
        let after = try await db.homeInput()
        let category = try #require(after.categories.first { $0["name"] == .string("茶") })
        #expect(
            after.settings["categoryNotes"]?.object?[category.recordID]?.array?.first == .string("下午,\"茶\"\n第二行"))
    }
}

@Test @MainActor func automaticAndExplicitDefaultLeaveCurrentBookAlone() async throws {
    try await withBooks { db, before in
        #expect(before.selectedBook?.recordID == "life")
        for selection in ["trade", ""] {
            try await db.apply(
                [LocalEdit(.settings, id: "main", changes: ["defaultLedgerId": .string(selection)])], at: csvTime)
            let snapshot = try await db.homeInput()
            #expect(snapshot.settings["defaultLedgerId"] == .string(selection))
            #expect(snapshot.preferences["lastLedgerId"] == "life")
            #expect(snapshot.selectedBook?.recordID == "life")
            var copy = snapshot
            copy.preferences["lastLedgerId"] = "removed"
            #expect(copy.selectedBook?.recordID == copy.books.first?.recordID)
        }
    }
}

@Test func exportDayMatchesLegacyUTCParseAndLocalDayAcrossDST() throws {
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    // March 9 UTC midnight is the evening of March 8 locally. The local day is 23 hours.
    let spring = try LedgerExport.bounds(start: "2026-03-09", end: "2026-03-09", zone: zone)
    #expect(spring.upperBound - spring.lowerBound == 23 * 3_600_000)
    #expect(spring.contains(spring.upperBound - 1))
    #expect(!spring.contains(spring.upperBound))
    let autumn = try LedgerExport.bounds(start: "2026-11-02", end: "2026-11-02", zone: zone)
    #expect(autumn.upperBound - autumn.lowerBound == 25 * 3_600_000)
}

@Test @MainActor func importedKeySaleUsesCopiedPurchaseAndVerifiesValue() async throws {
    try await withBooks { db, before in
        let source = try #require(before.books.first { $0.recordID == "trade" })
        let category: Fields = ["name": .string("点卡"), "tradeItemType": .string("cardKey")]
        var rows = before.rows.filter { $0["ledgerId"] == .string("trade") }
        for i in rows.indices {
            if rows[i].recordID == "buy" {
                rows[i]["tradeKeys"] = .array([
                    .object(["id": .string("one"), "value": .string("SAMPLE-A")]),
                    .object(["id": .string("two"), "value": .string("SAMPLE-B")]),
                ])
            } else {
                rows[i]["tradeKeyAllocations"] = .array([
                    .object([
                        "buyTransactionId": .string("buy"), "keyId": .string("two"), "value": .string("SAMPLE-B"),
                    ])
                ])
            }
        }
        let csv = try BackupCSV.encode(rows, categories: ["goods": category], books: ["trade": source])
        let id = try await db.createLedger(name: "卡密", kind: .trading, currency: "CNY", at: csvTime)
        let created = try await db.homeInput()
        let target = try #require(created.selectedBook)
        let index = try #require(rows.firstIndex { $0.recordID == "sale" })
        rows[index]["tradeKeyAllocations"] = .array([
            .object([
                "buyTransactionId": .string("buy"), "keyId": .string("two"), "value": .string("WRONG"),
            ])
        ])
        let invalid = try BackupCSV.encode(rows, categories: ["goods": category], books: ["trade": source])
        do {
            _ = try await db.importLedgerCSV(invalid, into: target, at: csvTime + 1)
            Issue.record("卡密值与买入批次不一致，不应入库")
        } catch is EntryFailure {}
        let rolledBack = try await db.homeInput()
        #expect(rolledBack.rows == created.rows && rolledBack.categories == created.categories)
        #expect(rolledBack.queued == created.queued)
        let result = try await db.importLedgerCSV(csv, into: target, at: csvTime + 2)
        #expect(result.added == 2 && result.categories == 1)
        let after = try await db.homeInput()
        let copies = after.rows.filter { $0["ledgerId"] == .string(id) }
        let purchase = try #require(copies.first { $0["type"] == .string("expense") })
        let sold = try #require(copies.first { $0["type"] == .string("income") })
        #expect(sold["tradeKeyAllocations"]?.array?.first?.object?["buyTransactionId"] == purchase["id"])
        #expect(sold["tradeKeyAllocations"]?.array?.first?.object?["keyId"] == .string("two"))
    }
}
