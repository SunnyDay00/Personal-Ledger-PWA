import Foundation
import LedgerCore
import Testing

@testable import LedgerUI

private func rowsForSearch() -> HomeInput {
    let categories: [Fields] = [
        ["id": .string("food"), "ledgerId": .string("a"), "name": .string("咖啡")],
        ["id": .string("rent"), "ledgerId": .string("a"), "name": .string("房租")],
        ["id": .string("books"), "ledgerId": .string("b"), "name": .string("书籍")],
    ]
    func row(_ id: String, _ book: String, _ category: String, _ amount: Int, _ time: Int) -> Fields {
        [
            "id": .string(id), "ledgerId": .string(book), "categoryId": .string(category),
            "type": .string(id == "1" ? "income" : "expense"),
            "amount": .number(Decimal(amount)), "date": .number(Decimal(time)),
            "note": .string(id == "3" ? "Work" : ""),
            "attachments": .array(id == "2" ? [.string("photo")] : []),
        ]
    }
    let groups: [Fields] = [
        [
            "id": .string("other"), "order": .number(2), "ledgerId": .string("a"),
            "categoryIds": .array([.string("food"), .string("rent"), .string("books")]),
        ],
        [
            "id": .string("daily"), "order": .number(1), "ledgerId": .string("a"),
            "categoryIds": .array([.string("food"), .string("food"), .string("gone")]),
        ],
    ]
    let rows = [
        row("1", "a", "food", 10, 0), row("2", "a", "rent", 11, 86_399_999),
        row("3", "b", "books", 12, 86_400_000), row("4", "a", "food", 9, -1),
    ]
    return HomeInput(books: [], categories: categories, rows: rows, groups: groups)
}

@Test func liveSearchAndStrictFilters() {
    let catalog = SearchCatalog(rowsForSearch(), ledgerID: "a")
    var filters = SearchFilters()
    func ids(_ term: String = "") -> [String] { catalog.matches(term, filters).map(\.recordID) }
    #expect(ids().isEmpty)
    #expect(ids("咖啡") == ["1", "4"])
    #expect(ids("11") == ["2"])
    #expect(ids("work").isEmpty)
    filters.comparison = .gt
    filters.amount = "10"
    #expect(ids() == ["2"] && filters.active && filters.badge == 0)
    filters.comparison = .lt
    #expect(ids() == ["4"])
    filters = SearchFilters()
    filters.image = .hasImage
    #expect(ids() == ["2"])
    filters.image = .noImage
    filters.type = .income
    #expect(ids() == ["1"])
}

@Test func searchGroupOwnershipAndAllLedgers() {
    let catalog = SearchCatalog(rowsForSearch(), ledgerID: "a")
    var filters = SearchFilters()
    #expect(catalog.groups.map(\.id) == ["daily", "other"])
    #expect(catalog.groups.last?.members == ["rent"])
    filters.group = "daily"
    filters.category = "rent"
    #expect(catalog.matches("", filters).isEmpty)
    filters.scope(true)
    #expect(filters.category == nil && filters.group == nil)
    #expect(catalog.matches("woRK", filters).map(\.recordID) == ["3"])
    #expect(catalog.matches("", filters).map(\.recordID) == ["3", "2", "1", "4"])
}

@Test func originalDateInputUsesUtcBoundariesIncludingLastMillisecond() {
    let selected = SearchDay(Date(ms: 0), zone: TimeZone(secondsFromGMT: 28800)!)
    #expect(selected.text == "1970-01-01")
    let catalog = SearchCatalog(rowsForSearch(), ledgerID: "a")
    var filters = SearchFilters()
    filters.scope(true)
    filters.start = selected
    filters.end = selected
    #expect(catalog.matches("", filters).map(\.recordID) == ["2", "1"])
    #expect(filters.badge == 1)
}

@Test func editingOrViewingDoesNotDiscardSearch() {
    var routes = HomeRoutes()
    routes.show(.search)
    #expect(routes.hidesBar && routes.searchVisible)
    routes.show(.edit(["id": .string("one")]))
    #expect(routes.searchCovered && routes.searchVisible && routes.hidesBar)
    routes.show(nil)
    #expect(routes.searchVisible && !routes.searchCovered)
    routes.show(.images(["photo"]))
    #expect(routes.viewingImages && routes.searchCovered)
    routes.show(nil)
    #expect(routes.searchVisible)
    routes.show(nil)
    #expect(!routes.searchVisible && !routes.hidesBar)
    routes.show(.budget)
    #expect(routes.hidesBar)
    routes.show(nil)
    #expect(!routes.hidesBar)
}

@Test @MainActor func imageWrappingAndBudgetConversion() {
    #expect(AttachmentViewer.wrapped(0, by: -1, count: 3) == 2)
    #expect(AttachmentViewer.wrapped(2, by: 1, count: 3) == 0)
    #expect(InputAmount.display(23, rate: Decimal(15) / 100) == "3.45")
    #expect(InputAmount.decimal("3,45") == Decimal(345) / 100)
    #expect(InputAmount.decimal("12x") == nil && InputAmount.decimal("") == nil)
}

@Test @MainActor func closeAndReopenKeepsLatestEdits() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try HomeReviewSource()
    let model = try await source.makeModel(directory: folder)
    model.overlay = .budget
    model.changeBudget(.display(.week))
    model.changeBudget(.amount(.month, .expense, 42))
    model.changeBudget(.amount(.month, .expense, 43))
    model.overlay = nil
    model.rememberSearch("  一  ")
    model.rememberSearch(nil)
    model.rememberSearch("二")
    await model.refresh()
    #expect(model.period == .week)
    #expect(model.budget.amount(.month, .expense) == 43)
    #expect(model.history == ["二"])
    #expect(model.input?.queued == 1)
    let data = try await model.attachment("review-icon")
    #expect(data == source.icon)
}
