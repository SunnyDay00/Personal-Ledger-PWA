import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

@MainActor private func catalog(defaultID: String = "life") throws -> AssistantCatalog {
    let fixture = try HomeReviewSource()
    func values(_ key: String) -> [Fields] { fixture.tables[key]?.map(\.value) ?? [] }
    return AssistantCatalog(
        books: values("ledgers"), categories: values("categories"), groups: values("categoryGroups"),
        rows: values("transactions"), rates: [:],
        clock: AssistantCalendar(now: Date(ms: 1_791_691_200_000), zone: .gmt), defaultID: defaultID)
}

@Test func assistantDatesAreLocalCalendarDays() throws {
    let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let now = try #require(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10, hour: 15)))
    let clock = AssistantCalendar(now: now, zone: zone)
    let (span, label) = try clock.range(["date_preset": .string("last_15_days")])
    #expect(label == "最近15个自然日（2024-02-25 至 2024-03-10）")
    #expect(span.upperBound - span.lowerBound + 1 == 359 * 3_600_000)
    let week = try clock.range(["date_preset": .string("this_week")])
    #expect(week.1 == "本周（2024-03-04 至 2024-03-10）")
    #expect(throws: AssistantFailure.self) {
        _ = try clock.range(["start_date": .string("2024-03-05"), "end_date": .string("2024-03-01")])
    }
}

@Test @MainActor func assistantCatalogAndDetailProjection() throws {
    let source = try catalog()
    let directory = try source.execute("get_ledger_catalog", [:])
    #expect(directory.list("ledgers").map { $0.text("name") } == ["个人生活"])
    let found = try source.execute(
        "find_transactions", ["transaction_kind": .string("expense"), "limit": .number(1)])
    #expect(found["total_matches"] == .number(2) && found["truncated"] == .bool(true))
    #expect(found.list("rows").first?.text("id") == "travel")
    let coffee = try source.execute(
        "find_transactions",
        [
            "category_group_names": .strings(["日常"]),
            "category_names": .strings(["餐饮"]), "min_amount_cny": .number(12), "max_amount_cny": .number(13),
        ])
    let row = try #require(coffee.list("rows").first)
    #expect(row.text("id") == "coffee" && row["note"] == nil && row["attachments"] == nil)
    let matching = try source.execute("find_transactions", ["note_keyword": .string("咖啡")])
    #expect(matching.list("rows").first?.text("note") == "咖啡")
    #expect(throws: AssistantFailure.self) { _ = try source.execute("delete_transactions", [:]) }
    let orphan = try catalog(defaultID: "absent")
    #expect(throws: AssistantFailure.self) { _ = try orphan.execute("find_transactions", [:]) }
}

@Test @MainActor func assistantSeparatesCashFlowAndProfit() throws {
    let source = try catalog()
    let report = try source.execute(
        "aggregate_transactions", ["ledger_scope": .string("all"), "group_by": .string("ledger")])
    #expect(report["mixed_ledger_types"] == .bool(true))
    #expect(report["total"]?.object?["amount_cny"] == .null)
    #expect(report["total"]?.object?["average_cny"] == .null)
    #expect(report["accounting_summary"]?.object?["net_cny"] == .number(70))
    #expect(report["trading_summary"]?.object?["buy_amount_cny"] == .number(202))
    let summary = try source.execute(
        "get_trading_summary",
        [
            "ledger_names": .strings(["买卖"]),
            "start_date": .string("2026-10-11"), "end_date": .string("2026-10-11"),
        ])
    let trade = try #require(summary.list("summaries").first)
    #expect(trade["buy_count"] == .number(0) && trade["sell_count"] == .number(1))
    #expect(trade.list("inventory").first?["quantity"] == .number(1))
    let realized = try #require(trade["realized"]?.object)
    #expect(realized["cost"]?.object?["amount_cny"] == .number(101))
    #expect(realized["profit"]?.object?["amount_cny"] == .number(Decimal(264) / 10))
}

@Test @MainActor func assistantDoesNotLeakOrInventDetails() throws {
    let data = try catalog()
    var evidence = AssistantEvidence()
    #expect(evidence.conflict("没有数据", required: true) != nil)
    let noRows = try data.execute("find_transactions", ["note_keyword": .string("没有这条备注")])
    evidence.results.append(noRows)
    #expect(evidence.conflict("共一笔", required: true) != nil)
    #expect(evidence.conflict("未找到符合条件的记录", required: true) == nil)
    evidence.results.append(try data.execute("find_transactions", ["include_notes": .bool(true)]))
    #expect(evidence.conflict("| 备注 | 金额 |\n|---|---|\n| 不存在 | 12 |", required: true) != nil)
    #expect(evidence.conflict("| 备注 | 金额 |\n|---|---|\n| 咖啡 | 12.5 |", required: true) == nil)
    #expect(evidence.traces.last?.recordCount == 3)
    let blocks = AssistantText.blocks(evidence.fallback())
    #expect(
        blocks.contains {
            if case .table(let rows) = $0 { return rows.count == 4 }
            return false
        })
    let questions = AssistantPrompts.suggestions("1. 新增一笔支出\n2. 统计三月支出\n3. 统计三月支出", skipping: [])
    #expect(questions.first == "统计三月支出？" && Set(questions).count == 4)
    #expect(!questions.contains { $0.contains("新增") })
}

@Test func assistantLimitsAmbiguityAndDeletedCategories() throws {
    let book: Fields = ["id": .string("a"), "name": .string("家庭")]
    let another: Fields = ["id": .string("b"), "name": .string("家庭日用")]
    let deleted: Fields = [
        "id": .string("d"), "ledgerId": .string("a"), "name": .string("旧分类"), "isDeleted": .bool(true),
    ]
    let items: [Fields] = (0..<101).map { day in
        [
            "id": .string("t\(day)"), "categoryId": .string("d"), "ledgerId": .string("a"), "amount": .number(1),
            "type": .string("expense"), "date": .number(Decimal(day) * 86_400_000),
            "tradeKeys": .array([.string("private")]),
        ]
    }
    let sample = AssistantCatalog(
        books: [book, another], categories: [deleted], groups: [], rows: items, rates: [:],
        clock: AssistantCalendar(now: Date(ms: 1_791_691_200_000), zone: .gmt), defaultID: "a")
    #expect(throws: AssistantFailure.self) {
        _ = try sample.execute("get_ledger_catalog", ["ledger_names": .strings(["家"])])
    }
    let details = try sample.execute(
        "find_transactions", ["ledger_names": .strings(["家庭"]), "limit": .number(120)])
    #expect(details["tie_count_at_top"] == .number(101) && details.list("rows").count == 50)
    #expect(details.list("rows").first?.text("category") == "旧分类（已删除）")
    #expect(details.list("rows").first?["tradeKeys"] == nil)
    let groups = try sample.execute("aggregate_transactions", ["group_by": .string("day")])
    #expect(groups.list("groups").count == 100 && groups["truncated"] == .bool(true))
    #expect(groups["total"]?.object?["expense_cny"] == .number(101))
}

@Test func assistantStreamAssemblesFragmentsWithoutReasoning() throws {
    var stream = AssistantStream()
    try stream.append(
        Data(
            #"{"choices":[{"delta":{"reasoning_content":"hidden","tool_calls":[{"index":0,"id":"q","function":{"name":"find_","arguments":"{"}}]}}]}"#
                .utf8))
    try stream.append(
        Data(
            #"{"choices":[{"finish_reason":"tool_calls","delta":{"tool_calls":[{"index":0,"function":{"name":"transactions","arguments":"}"}}]}}]}"#
                .utf8))
    #expect(stream.ended && stream.content.isEmpty && stream.calls.count == 1)
    #expect(stream.calls.first?.name == "find_transactions" && stream.calls.first?.arguments == "{}")
}

@Test @MainActor func assistantRequiresConsentAndRespectsOfflineMode() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let model = try await HomeReviewSource(assistant: true).makeModel(directory: dir)
    model.selectAssistant(true)
    await model.chat.reload()
    #expect(model.chat.ready && model.chat.messages.count == 2)
    model.syncStatus.online = false
    model.chat.send(.question("统计本月收入"))
    #expect(model.chat.prompt == nil && !model.chat.generating)
    model.syncStatus.online = true
    model.chat.send(.question("统计本月收入"))
    #expect(model.chat.prompt != nil && !model.chat.generating)
    model.chat.prompt = nil
    model.select(.home)
    #expect(model.assistantMounted && !model.showingAssistant)
    model.select(.stats)
    #expect(model.chat.messages.count == 2)
    model.selectAssistant(false)
    #expect(!model.assistantMounted)
}
