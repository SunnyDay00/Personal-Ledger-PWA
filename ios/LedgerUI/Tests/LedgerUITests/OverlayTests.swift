import Foundation
import LedgerCore
import Testing
import UIKit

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

@Test func motionRequiresIntentAndDistance() {
    let zero = CGSize.zero
    #expect(LedgerMotion.periodStep(CGSize(width: -69, height: 8), predicted: zero) == 1)
    #expect(LedgerMotion.periodStep(CGSize(width: 34, height: 3), predicted: CGSize(width: 115, height: 5)) == -1)
    #expect(
        LedgerMotion.periodStep(CGSize(width: 34, height: 3), predicted: CGSize(width: -140, height: 5)) == nil)
    #expect(LedgerMotion.periodStep(CGSize(width: 82, height: -80), predicted: zero) == nil)
    #expect(LedgerMotion.periodStep(CGSize(width: 10, height: 1), predicted: CGSize(width: 300, height: 0)) == nil)
    #expect(LedgerMotion.shouldClose(CGSize(width: 6, height: 118), predicted: zero))
    #expect(LedgerMotion.shouldClose(CGSize(width: 0, height: 52), predicted: CGSize(width: 0, height: 220)))
    #expect(!LedgerMotion.shouldClose(CGSize(width: 0, height: 42), predicted: CGSize(width: 0, height: 220)))
    #expect(!LedgerMotion.shouldClose(CGSize(width: 130, height: 109), predicted: zero))
    #expect(!LedgerMotion.shouldClose(CGSize(width: 2, height: -155), predicted: zero))
}

@Test func bottomBarTargetsRespectSafeWidthAndLayoutDirection() {
    for width: CGFloat in [288, 361, 440] {
        for reversed in [false, true] {
            let rail = LedgerTabRail(width: width, reversed: reversed)
            let slots: [LedgerTab?] = [.home, .stats, nil, .ledgers, .settings]
            for (index, tab) in slots.enumerated() {
                let x = 8 + (CGFloat(reversed ? 4 - index : index) + 0.5) * (width - 16) / 5
                if let tab { #expect(abs(rail.center(tab) - x) < 0.01) }
                #expect(rail.target(CGPoint(x: x, y: 30)) == tab)
            }
            #expect(rail.target(CGPoint(x: width + 30, y: 32)) == nil)
            #expect(rail.target(CGPoint(x: 30, y: -50)) == nil)
            #expect(rail.target(CGPoint(x: 30, y: 110)) == nil)
        }
    }
}

@Test @MainActor func bottomBarOnlyCommitsAValidDropOnce() throws {
    var actions: [String] = []
    let bar = NativeBottomBarView { event in
        if let type = event["type"] as? String {
            actions.append(event["tab"] as? String ?? type)
        }
    }
    let rail = LedgerTabRail(width: 361, reversed: false)
    bar.semanticContentAttribute = .forceLeftToRight
    bar.frame = CGRect(x: 0, y: 0, width: rail.width, height: 64)
    let options = NativeBottomBarOptions(
        selectedTab: "home", statsMode: "stats", trading: false, themeMode: "light", tintColor: .systemBlue)
    bar.update(options)
    bar.layoutIfNeeded()
    let material = try #require(bar.subviews.compactMap { $0 as? UIVisualEffectView }.first)
    let lens = try #require(
        material.contentView.subviews.first { $0.accessibilityIdentifier == "native-bottom-bar-lens" })
    let home = CGPoint(x: rail.center(.home), y: 32)
    let stats = CGPoint(x: rail.center(.stats), y: 32)
    let add = CGPoint(x: rail.width / 2, y: 32)
    let settings = CGPoint(x: rail.center(.settings), y: 32)
    let away = CGPoint(x: stats.x, y: -90)
    for end in [home, add, away] {
        bar.track(.began, at: home, velocity: 320)
        bar.track(.changed, at: stats, velocity: 210)
        bar.track(.changed, at: stats, velocity: 0)
        #expect(actions == ["scrub"])
        bar.track(.ended, at: end, velocity: 0)
        #expect(actions == ["scrub"])
        #expect(lens.center == home)
        actions.removeAll()
    }
    for phase in [UIGestureRecognizer.State.cancelled, .failed] {
        bar.track(.began, at: home, velocity: 240)
        bar.track(.changed, at: stats, velocity: 170)
        bar.track(phase, at: stats, velocity: 0)
        bar.track(.ended, at: stats, velocity: 0)
        #expect(lens.center == home)
        #expect(actions == ["scrub"])
        actions.removeAll()
    }
    bar.track(.began, at: home, velocity: 120)
    bar.track(.changed, at: stats, velocity: 250)
    bar.track(.changed, at: add, velocity: 500)
    bar.update(options)
    #expect(lens.center == add)
    bar.track(.changed, at: settings, velocity: 70)
    #expect(actions == ["scrub", "scrub"])
    bar.track(.ended, at: settings, velocity: 0)
    bar.track(.ended, at: settings, velocity: 0)
    #expect(lens.center == settings)
    #expect(actions == ["scrub", "scrub", "settings"])
}
