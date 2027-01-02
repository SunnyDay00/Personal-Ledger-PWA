import CryptoKit
import SwiftUI
import UIKit
import XCTest

@testable import LedgerCore
@testable import LedgerUI

/// Test-only synthetic data written to the production native storage schema.
@MainActor final class HomeReviewSource {
    let tables: [String: [SourceRecord]]
    let icon: Data

    init(assistant: Bool = false, pendingIcon: Bool = false, operations: [SourceRecord] = []) throws {
        #if SWIFT_PACKAGE
            let resources = Bundle.module
        #else
            let resources = Bundle(for: HomeReview.self)
        #endif
        let records = try XCTUnwrap(resources.url(forResource: "HomeReview", withExtension: "json"))
        let image = try XCTUnwrap(resources.url(forResource: "ReviewImage", withExtension: "png"))
        icon = try Data(contentsOf: image)
        let source = try JSONDecoder().decode([String: [Fields]].self, from: Data(contentsOf: records))
        var converted = try source.mapValues { rows in
            try rows.map { row in
                let key = try XCTUnwrap(row["id"]?.string ?? row["key"]?.string)
                return SourceRecord(id: key, value: row)
            }
        }
        converted["images"] = [
            SourceRecord(
                id: "review-icon", value: ["key": .string("review-icon")],
                bytes: icon.count, mime: "image/png")
        ]
        if !operations.isEmpty { converted["operationLogs"] = operations }
        if pendingIcon {
            converted["pending_uploads"] = [
                SourceRecord(
                    id: "review-icon",
                    value: ["key": .string("review-icon"), "createdAt": .number(1_791_691_200_000)],
                    bytes: icon.count, mime: "image/png")
            ]
        }
        if assistant {
            converted["aiConfig"] = [
                SourceRecord(id: "main", value: ["id": .string("main"), "apiKey": .string("offline-review-only")])
            ]
            converted["aiConversations"] = [
                SourceRecord(
                    id: "review-chat",
                    value: [
                        "id": .string("review-chat"), "title": .string("本月支出情况"),
                        "defaultLedgerId": .string("life"),
                        "createdAt": .number(1_791_691_200_000), "updatedAt": .number(1_791_691_200_002),
                    ])
            ]
            converted["aiMessages"] = [
                SourceRecord(
                    id: "ask",
                    value: [
                        "id": .string("ask"), "conversationId": .string("review-chat"), "role": .string("user"),
                        "status": .string("complete"), "content": .string("本月支出情况"),
                        "createdAt": .number(1_791_691_200_000),
                    ]),
                SourceRecord(
                    id: "answer",
                    value: [
                        "id": .string("answer"), "conversationId": .string("review-chat"),
                        "role": .string("assistant"),
                        "status": .string("complete"), "createdAt": .number(1_791_691_200_001),
                        "content": .string(
                            "本月共支出 **30 元**，共 2 笔。\n\n| 分类 | 金额 |\n|---|---:|\n| 公交 | ¥17.50 |\n| 餐饮 | ¥12.50 |"),
                        "queryTraces": .array([
                            .object([
                                "tool": .string("aggregate_transactions"),
                                "label": .string("聚合统计（category）"), "ledgerNames": .array([.string("个人生活")]),
                                "dateRange": .string("本月（2026-10-01 至 2026-10-11）"), "recordCount": .number(2),
                            ])
                        ]),
                    ]),
            ]
        }
        tables = converted
    }

    func install(in db: LedgerDatabase) async throws {
        try await db.loadReview(tables, icon: icon)
    }

    func makeModel(directory: URL) async throws -> LedgerHomeModel {
        let db = try LedgerDatabase(directory: directory, testKey: SymmetricKey(size: .bits256))
        try await self.install(in: db)
        let model = LedgerHomeModel(database: db)
        await model.refresh()
        model.setPeriod(.month, date: Date(ms: 1_791_691_200_000))
        return model
    }
}

extension LedgerDatabase {
    fileprivate func loadReview(_ tables: [String: [SourceRecord]], icon: Data) throws {
        guard try !isActive() else { throw LedgerFailure.busy }
        try openNativeStore()
        let dataset = try activeID()
        try storage.transaction {
            for (name, records) in tables {
                guard let table = LocalTable(rawValue: name) else { throw LedgerFailure.invalidRecord }
                for row in records {
                    try storage.save(dataset, table, row)
                    if row.bytes != nil {
                        guard row.id == "review-icon" && row.bytes == icon.count else {
                            throw LedgerFailure.corrupt
                        }
                        _ = try storage.part(dataset, table, row.id, offset: 0, storing: icon)
                    }
                }
            }
            for (key, value) in ["lastLedgerId": "life", "personal-ledger-search-history": #"["咖啡","通勤"]"#] {
                try storage.save(dataset, .preferences, SourceRecord(id: key, value: ["raw": .string(value)]))
            }
            _ = try reconcile(dataset)
        }
    }
}

final class HomeReview: XCTestCase {
    @MainActor private static func frontScene() async throws -> UIWindowScene {
        for _ in 0..<100 {
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
            {
                return scene
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #if SWIFT_PACKAGE
            throw XCTSkip("截图需要 PersonalLedgerReview 前台测试宿主")
        #else
            throw LedgerFailure.unavailable
        #endif
    }

    @MainActor func testRapidTabTapsReuseLargeLedger() async throws {
        let scene = try await Self.frontScene()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = try HomeReviewSource()
        let db = try LedgerDatabase(directory: directory, testKey: SymmetricKey(size: .bits256))
        var tables = source.tables
        var rows = try XCTUnwrap(tables["transactions"])
        for index in 0..<5000 {
            let id = "synthetic-\(index)"
            let date = Int64(1_791_691_200_000) - Int64(index) * 60_000
            let fields: Fields = [
                "id": .string(id), "ledgerId": .string("life"), "categoryId": .string("food"),
                "type": .string("expense"), "date": .number(Decimal(date)), "amount": .number(1),
            ]
            rows.append(SourceRecord(id: id, value: fields))
        }
        tables["transactions"] = rows
        try await db.loadReview(tables, icon: source.icon)
        let model = LedgerHomeModel(database: db)
        model.syncStatus.online = false
        await model.refresh()
        model.setPeriod(.month, date: Date(ms: 1_791_691_200_000))
        let initial = try XCTUnwrap(model.pages?.current)
        XCTAssertEqual(initial.report.expense, 5030)
        let book = try XCTUnwrap(model.book)
        let input = try XCTUnwrap(model.input)
        let clock = ContinuousClock()
        // Measure only the former synchronous computations. No frame-rate
        // assertion on a shared runner; reuse is checked by identity below.
        let start = clock.now
        let timeline = try HomeProjection(book: book, query: model.query)
        let report = StatsProjection(book: book, timeline: timeline, period: model.period)
        let cards = LedgerCardData.list(input)
        let recalculation = start.duration(to: clock.now)
        XCTAssertEqual(initial.report.count, report.count)
        XCTAssertEqual(model.ledgerCards.map(\.totals), cards.map(\.totals))

        let window = UIWindow(windowScene: scene)
        let previous = scene.keyWindow
        window.rootViewController = UIHostingController(
            rootView: LedgerShell(model: model, publishShortcuts: false))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await settle(window)
        let tabs: [LedgerTab] = [.stats, .ledgers, .settings, .home]
        let buttons = try tabs.map { tab in
            try XCTUnwrap(Self.find("native-bottom-bar-\(tab.rawValue)", in: window) as? UIButton)
        }
        let lens = try XCTUnwrap(Self.find("native-bottom-bar-lens", in: window))
        var longest = Duration.zero
        for index in 0..<12 {
            let item = index % tabs.count
            let button = buttons[item]
            let before = clock.now
            button.sendActions(for: .touchUpInside)
            longest = max(longest, before.duration(to: clock.now))
            XCTAssertTrue(button.isSelected)
            XCTAssertEqual(model.tab, tabs[item])
            XCTAssertTrue(model.pages?.current === initial)
            XCTAssertEqual(
                lens.convert(lens.bounds, to: window).midX,
                button.convert(button.bounds, to: window).midX, accuracy: 1)
            try await Task.sleep(for: .milliseconds(75))
        }
        try await settle(window)
        XCTAssertEqual(model.tab, .home)
        XCTAssertTrue(Self.find("native-bottom-bar-lens", in: window) === lens)
        XCTAssertNil(model.errorMessage)
        print("TabTiming synthetic=5000 recompute=\(recalculation) maxHandler=\(longest)")
    }

    @MainActor func testHomeAndOverlaysOnDevice() async throws {
        let scene = try await Self.frontScene()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = try HomeReviewSource(pendingIcon: true)
        let model = try await source.makeModel(directory: directory)
        let shell = LedgerShell(model: model, publishShortcuts: false)
        let host = UIHostingController(rootView: shell)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        let previous = scene.keyWindow
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        let initial = try XCTUnwrap(model.timeline)
        XCTAssertEqual(initial.income, 100)
        XCTAssertEqual(initial.expense, 30)
        XCTAssertEqual(initial.third, 70)
        XCTAssertEqual(initial.budget?.left, 5)
        window.overrideUserInterfaceStyle = .light
        try await record("01-普通本-浅色", window, model)
        let button = try XCTUnwrap(Self.find("native-bottom-bar-home", in: window))
        var ancestor = button.superview
        while let candidate = ancestor, !(candidate is UIVisualEffectView) { ancestor = candidate.superview }
        let bar = try XCTUnwrap(ancestor?.superview)
        let rect = bar.convert(bar.bounds, to: window)
        XCTAssertEqual(rect.height, 64, accuracy: 0.5)
        XCTAssertEqual(rect.width, min(440, window.safeAreaLayoutGuide.layoutFrame.width - 32), accuracy: 0.5)
        XCTAssertEqual(rect.midX, window.safeAreaLayoutGuide.layoutFrame.midX, accuracy: 0.5)
        XCTAssertEqual(window.bounds.maxY - rect.maxY, 24, accuracy: 0.5)
        try await reviewDrag(try XCTUnwrap(bar as? NativeBottomBarView), window, model)
        window.overrideUserInterfaceStyle = .dark
        try await record("02-普通本-深色", window, model)
        window.overrideUserInterfaceStyle = .light
        model.overlay = .budget
        try await record("03-预算设置", window, model)
        XCTAssertTrue(bar.isHidden)
        model.overlay = .search
        try await record("04-搜索与历史", window, model)
        model.overlay = .images(["review-icon"])
        try await record("05-图片预览", window, model)
        model.overlay = nil
        XCTAssertTrue(model.routes.searchVisible)
        model.overlay = nil
        XCTAssertTrue(model.switchBook("trade"))
        XCTAssertNil(model.timeline?.budget)
        XCTAssertEqual(model.timeline?.third, Decimal(264) / 10)
        try await record("06-买卖本", window, model)
        XCTAssertFalse(bar.isHidden)
        XCTAssertTrue(Self.find("native-bottom-bar-home", in: window) === button)
        let rows = try XCTUnwrap(model.input?.rows)
        model.beginEntry(.income)
        try await record("07-选择卖出类目", window, model)
        model.overlay = .edit(try XCTUnwrap(rows.first { $0.recordID == "sale" }))
        try await record("08-卖出批次与费用", window, model)
        model.overlay = .edit(try XCTUnwrap(rows.first { $0.recordID == "buy" }))
        try await record("09-买入数量与单价", window, model)
        model.overlay = nil
        XCTAssertTrue(model.switchBook("life"))
        model.beginEntry(.expense)
        try await record("10-新增支出选分类", window, model)
        model.overlay = .edit(try XCTUnwrap(rows.first { $0.recordID == "coffee" }))
        try await record("11-编辑附件与键盘", window, model)
        model.overlay = nil
        XCTAssertEqual(model.input?.rows, rows)
        try await recordStatistics(window, model)
        try await recordLedgerManagement(window, model)
        try await recordAssistantSetup(window, model)
        try await recordSettings(window, model)
        XCTAssertTrue(Self.find("native-bottom-bar-home", in: window) === button)
        XCTAssertEqual(model.input?.rows, rows)
    }

    @MainActor private func recordStatistics(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        model.select(.stats)
        let book = try XCTUnwrap(model.book)
        let timeline = try XCTUnwrap(model.timeline)
        let report = StatsProjection(book: book, timeline: timeline, period: model.period)
        XCTAssertEqual(report.balance, 70)
        try await record("12-统计支出占比", window, model)
        let categories = report.slices(.expense, .category)
        let food = try XCTUnwrap(categories.firstIndex { $0.id == "food" })
        model.stats.open(categories[food], at: food)
        try await record("13-餐饮分类明细", window, model)
        model.stats.detail = nil
        model.stats.grouping = .group
        let daily = try XCTUnwrap(report.slices(.expense, .group).first)
        XCTAssertEqual(daily.amount, 30)
        window.overrideUserInterfaceStyle = .dark
        model.stats.open(daily, at: 0)
        try await record("14-日常分组明细深色", window, model)
        model.stats.detail = nil
        model.stats.chart = .bar
        try await record("15-月支出柱图深色", window, model)
        window.overrideUserInterfaceStyle = .light
        model.stats.chart = .line
        model.stats.type = .income
        model.setPeriod(.year, date: model.date)
        try await record("16-年收入走势", window, model)
        model.setPeriod(.month, date: Date(ms: 1_767_312_000_000))
        model.stats.chart = .pie
        model.stats.grouping = .category
        try await record("17-空周期", window, model)
        model.setPeriod(.month, date: Date(ms: 1_791_691_200_000))
        XCTAssertTrue(model.switchBook("trade"))
        let trading = try XCTUnwrap(model.book)
        let tradeTimeline = try XCTUnwrap(model.timeline)
        let trade = StatsProjection(book: trading, timeline: tradeTimeline, period: model.period)
        XCTAssertEqual(trade.balance, -Decimal(746) / 10)
        XCTAssertEqual(trade.profit, Decimal(264) / 10)
        try await record("18-买卖统计结余", window, model)
        let goods = try XCTUnwrap(trade.slices(.income, .category).first)
        model.stats.open(goods, at: 0)
        try await record("19-卖出明细", window, model)
        let sale = try XCTUnwrap(goods.rows.first)
        model.openTransactionOnHome(sale)
        try await record("20-跳转首页定位流水", window, model)
        XCTAssertEqual(model.date.ms, sale["date"]?.millis)
        XCTAssertEqual(model.tab, .home)
        XCTAssertNil(model.stats.detail)
    }

    @MainActor private func recordLedgerManagement(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        model.select(.ledgers)
        XCTAssertEqual(model.currentLedgerID, "trade")
        let cards = LedgerCardData.list(try XCTUnwrap(model.input))
        XCTAssertEqual(cards.first { $0.id == "life" }?.totals.balance, 70)
        XCTAssertEqual(cards.first { $0.id == "trade" }?.totals.balance, -Decimal(746) / 10)
        try await record("21-账本管理", window, model)
        model.ledgerDraft = LedgerDraft(expanded: true, name: "家庭账本")
        try await record("22-内联新建账本", window, model)
        window.endEditing(true)
        model.ledgerDraft = LedgerDraft()
        try await settle(window)
        XCTAssertTrue(model.switchBook("life"))
        window.overrideUserInterfaceStyle = .dark
        try await record("23-切换账本深色", window, model)
        XCTAssertEqual(model.tab, .ledgers)
        XCTAssertEqual(model.currentLedgerID, "life")
    }

    @MainActor private func recordAssistantSetup(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        window.overrideUserInterfaceStyle = .light
        model.selectAssistant(true)
        try await record("24-助手未配置", window, model)
        XCTAssertFalse(model.chat.ready)
        XCTAssertNotNil(model.chat.history)
    }

    @MainActor func testAssistantOfflineOnDevice() async throws {
        let scene = try await Self.frontScene()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = try await HomeReviewSource(assistant: true).makeModel(directory: folder)
        model.syncStatus.online = false
        model.selectAssistant(true)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(
            rootView: LedgerShell(model: model, publishShortcuts: false))
        let previous = scene.keyWindow
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await record("25-助手离线对话和依据", window, model)
        XCTAssertTrue(model.chat.ready)
        XCTAssertFalse(model.chat.online)
        XCTAssertEqual(model.chat.messages.last?.queryTraces.first?.recordCount, 2)
        model.chat.drawer = true
        try await record("26-对话历史抽屉", window, model)
        window.overrideUserInterfaceStyle = .dark
        model.chat.change(.new)
        try await record("27-助手新对话深色", window, model)
        XCTAssertTrue(model.chat.messages.isEmpty)
        XCTAssertEqual(model.chat.questions.count, 4)
    }

    @MainActor private func recordSettings(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        model.select(.settings)
        try await record("28-设置首页", window, model)
        model.settingsDestination = .security
        try await record("29-云同步与备份本地模式", window, model)
        model.preferences.login.registering = true
        try await record("30-注册邀请码", window, model)
        model.settingsDestination = nil
        XCTAssertFalse(model.preferences.login.registering)
        model.overlay = .syncLog
        try await record("31-同步日志空状态", window, model)
        model.overlay = nil
        model.settingsDestination = .defaultLedger
        try await record("32-选择默认账本", window, model)
        model.settingsDestination = nil
        model.settingsDestination = .ai
        try await record("33-助手设置未配置", window, model)
        let editor = try XCTUnwrap(model.preferences.assistantEditor)
        XCTAssertTrue(!editor.loading && !editor.saved && editor.choice == .flash)
        editor.edit("offline-review-only")
        await editor.select(.pro)
        try await record("34-切换模型保留未保存输入", window, model)
        XCTAssertTrue(editor.canSave && !editor.saved && !editor.revealing)
        await editor.save()
        XCTAssertEqual(editor.confirmation, .consent)
        await editor.confirm(.consent, for: editor.draftID)
        window.overrideUserInterfaceStyle = .dark
        try await record("35-助手密钥已保存深色", window, model)
        XCTAssertTrue(editor.saved && !editor.canSave && editor.choice == .pro)
        editor.confirmation = .remove
        await editor.confirm(.remove, for: editor.draftID)
        try await record("36-助手密钥已删除", window, model)
        XCTAssertTrue(!editor.saved && editor.choice == .pro)
        model.settingsDestination = nil
        window.overrideUserInterfaceStyle = .light
        model.settingsDestination = .ledgers
        let books = try XCTUnwrap(model.preferences.bookSettings)
        try await record("37-多账本管理与日期筛选", window, model)
        books.open(nil)
        XCTAssertEqual(books.form.kind, .accounting)
        try await record("38-新建记账本", window, model)
        books.form.kind = .trading
        books.form.name = "库存"
        books.form.theme = "#FF9500"
        window.overrideUserInterfaceStyle = .dark
        try await record("39-新建买卖本深色", window, model)
        books.cancel()
        window.overrideUserInterfaceStyle = .light
        let life = try XCTUnwrap(model.input?.books.first(where: { $0.recordID == "life" }))
        books.open(life)
        XCTAssertTrue(books.locked)
        try await record("40-编辑账本已有流水锁定类型", window, model)
        books.cancel()
        model.settingsDestination = nil
        XCTAssertNil(model.preferences.bookSettings)
        try await recordCategories(window, model)
        try await recordAutoRecords(window, model)
        try await recordImageCache(window, model)
        model.settingsDestination = .history
        let history = try await model.preferences.operationHistory()
        XCTAssertTrue(history.isEmpty)
        try await recordEmptyHistory(window, model)
        model.settingsDestination = nil
        try await recordAppearance(window, model)
        try await recordShortcuts(window, model)
        try await recordOtherSettings(window, model)
    }

    @MainActor private func recordCategories(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        XCTAssertTrue(model.switchBook("life"))
        model.settingsDestination = .categories
        let page = try XCTUnwrap(model.preferences.categorySettings)
        await page.load()
        try await record("41-当前账本分类排序", window, model)
        let data = try XCTUnwrap(page.catalog)
        XCTAssertEqual(data.id, "life")
        XCTAssertTrue(page.sorting && !page.onlyUngrouped)
        page.onlyUngrouped = true
        try await record("42-未归组筛选空状态", window, model)
        XCTAssertTrue(data.categories("expense", ungrouped: true).isEmpty)
        page.onlyUngrouped = false
        page.openGroup(try XCTUnwrap(data.groups.first))
        try await record("43-编辑分类组", window, model)
        XCTAssertEqual(page.group.members.count, 2)
        page.dismiss()
        page.sorting = false
        try await record("44-分类删除模式", window, model)
        page.ask(.remove("food"))
        page.target = "bus"
        XCTAssertEqual(page.panel, .transfer("food"))
        try await record("45-转移使用中的分类", window, model)
        page.dismiss()
        page.openCategory()
        try await record("46-添加支出分类和图标", window, model)
        page.dismiss()
        model.settingsDestination = nil
        XCTAssertTrue(model.switchBook("trade"))
        model.settingsDestination = .categories
        let trade = try XCTUnwrap(model.preferences.categorySettings)
        await trade.load()
        window.overrideUserInterfaceStyle = .dark
        try await record("47-买卖类目深色", window, model)
        let goods = try XCTUnwrap(trade.catalog?.items.first)
        trade.sorting = false
        trade.openCategory(goods)
        try await record("48-编辑买卖类目锁定物品类型", window, model)
        trade.dismiss()
        trade.ask(.remove("goods"))
        try await record("49-无可用转移目标", window, model)
        trade.dismiss()
        model.settingsDestination = nil
        window.overrideUserInterfaceStyle = .light
        XCTAssertTrue(model.switchBook("life"))
    }

    @MainActor private func recordAutoRecords(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        model.settingsDestination = .autoRecords
        let page = try XCTUnwrap(model.preferences.autoRecords)
        XCTAssertTrue(page.list.rows.isEmpty)
        try await record("50-自动记录空列表", window, model)
        page.open()
        page.draft.name = "每周通勤"
        page.draft.icon = "Bus"
        XCTAssertEqual(page.draft.ledgerID, "life")
        try await record("51-自动记录基本信息", window, model)
        page.next()
        page.draft.categoryID = "bus"
        page.draft.amount = "18.50"
        page.draft.schedule.kind = .weekly
        page.draft.schedule.weekdays = [1, 3, 5]
        try await record("52-每周多选记录规则", window, model)
        window.endEditing(true)
        await page.apply(.save(page.draft))
        try await settle(window)
        let rule = try XCTUnwrap(page.list.rows.first?.rule)
        XCTAssertFalse(page.presenting)
        XCTAssertEqual(page.list.enabled, 1)
        try await record("53-自动记录列表与摘要", window, model)
        page.bulkMenu = true
        try await record("54-自动记录全部启停菜单", window, model)
        page.open(rule)
        page.next()
        page.draft.schedule.kind = .monthly
        page.draft.schedule.dayOfMonth = 31
        window.overrideUserInterfaceStyle = .dark
        try await record("55-编辑每月日期深色", window, model)
        page.dismiss()
        window.overrideUserInterfaceStyle = .light
        await page.apply(.all(false, expected: page.list.rows.map(\.rule)))
        XCTAssertEqual(page.list.enabled, 0)
        XCTAssertEqual(page.list.expense, Decimal(185) / 10)
        try await record("56-关闭后保留自动记录金额", window, model)
        model.settingsDestination = nil
        XCTAssertNil(model.preferences.autoRecords)
    }

    @MainActor private func recordImageCache(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        model.settingsDestination = .storage
        let page = try XCTUnwrap(model.preferences.imageCache)
        await page.load()
        XCTAssertEqual(page.status?.count, 1)
        XCTAssertEqual(page.status?.limit, .mb200)
        try await record("57-存储空间与默认上限", window, model)
        await page.apply(.select(.gb1))
        window.overrideUserInterfaceStyle = .dark
        XCTAssertEqual(page.status?.limit, .gb1)
        try await record("58-图片缓存容量深色", window, model)
        page.askToClear()
        let request = try XCTUnwrap(page.confirmation)
        page.confirmation = nil
        await page.apply(.clear(request))
        window.overrideUserInterfaceStyle = .light
        XCTAssertEqual(page.status?.summary, "0 张 (0.00 MB)")
        try await record("59-清空后的图片缓存", window, model)
        model.settingsDestination = nil
        XCTAssertNil(model.preferences.imageCache)
    }

    @MainActor private func recordEmptyHistory(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        try await record("60-操作历史空状态", window, model)
    }

    @MainActor func testOperationHistoryOnDevice() async throws {
        let scene = try await Self.frontScene()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = try await HomeReviewSource(operations: reviewOperations()).makeModel(directory: folder)
        model.syncStatus.online = false
        model.select(.settings)
        model.settingsDestination = .history
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: LedgerShell(model: model, publishShortcuts: false))
        let previous = scene.keyWindow
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        window.overrideUserInterfaceStyle = .light
        try await record("61-操作历史六类记录和兼容项", window, model)
        window.overrideUserInterfaceStyle = .dark
        try await record("62-操作历史深色", window, model)
        let history = try await model.preferences.operationHistory()
        XCTAssertEqual(history.map(\.type), ["add", "edit", "delete", "restore", "import", "export", "legacy"])
    }

    @MainActor private func recordAppearance(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        let state = model.preferences
        model.settingsDestination = .theme
        window.overrideUserInterfaceStyle = .light
        XCTAssertEqual(model.appearance.mode, .auto)
        try await record("63-主题跟随系统与八色选择", window, model)
        window.overrideUserInterfaceStyle = .unspecified
        state.changeAppearance(.mode(.dark))
        state.changeAppearance(.color("#AF52DE"))
        await state.finishSettingsWrites()
        XCTAssertEqual(model.book?.theme, "#AF52DE")
        try await record("64-深色模式紫色主题", window, model)
        state.changeAppearance(.mode(.light))
        state.changeAppearance(.color("#FF9500"))
        await state.finishSettingsWrites()
        try await record("65-浅色模式橙色主题", window, model)
        model.settingsDestination = .layout
        try await record("66-键盘高度与分类列数默认值", window, model)
        state.changeAppearance(.height(20))
        state.changeAppearance(.columns(4))
        await state.finishSettingsWrites()
        try await record("67-界面布局最小值", window, model)
        state.changeAppearance(.height(60))
        state.changeAppearance(.columns(6))
        await state.finishSettingsWrites()
        try await record("68-界面布局最大值", window, model)
        model.settingsDestination = nil
        state.changeAppearance(.contrast(true))
        model.select(.home)
        let row = try XCTUnwrap(model.input?.rows.first { $0.recordID == "coffee" })
        model.overlay = .edit(row)
        await state.finishSettingsWrites()
        try await record("69-录入应用新布局和字体增强", window, model)
        model.overlay = nil
        model.select(.settings)
    }

    @MainActor private func recordShortcuts(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        XCTAssertTrue(model.switchBook("life"))
        model.settingsDestination = .shortcuts
        let page = try XCTUnwrap(model.preferences.shortcuts)
        XCTAssertTrue(page.actions.isEmpty)
        try await record("70-桌面快捷方式空状态", window, model)
        page.open()
        XCTAssertEqual(page.title, "个人生活 支出")
        try await record("71-快捷方式名称账本和动作", window, model)
        await page.save()
        page.open()
        page.select(ledgerID: "trade", type: "income")
        XCTAssertEqual(page.title, "买卖本 卖出")
        try await record("72-买卖本快捷方式卖出", window, model)
        await page.save()
        let sale = try XCTUnwrap(page.actions.last)
        await page.apply(.move(id: sale.id, delta: -1), expected: page.actions)
        XCTAssertEqual(page.actions.first?.id, sale.id)
        try await record("73-上移后的快捷方式列表", window, model)
        page.open(try XCTUnwrap(page.actions.first))
        page.title = "商品卖出"
        try await record("74-编辑快捷方式自定义名称", window, model)
        await page.save()
        for (ledger, type) in [("life", "income"), ("trade", "expense")] {
            page.open()
            page.select(ledgerID: ledger, type: type)
            await page.save()
        }
        XCTAssertFalse(page.canCreate)
        model.preferences.changeAppearance(.mode(.dark))
        await model.preferences.finishSettingsWrites()
        try await record("75-四个快捷方式深色", window, model)
        let first = try XCTUnwrap(model.homeMenu?.first)
        XCTAssertEqual(first.title, "商品卖出")
        XCTAssertTrue(model.handleShortcut(first.item))
        XCTAssertEqual(model.entryTarget, "trade")
        try await record("76-桌面快捷操作进入卖出", window, model)
        model.overlay = nil
        try await settle(window)
        model.settingsDestination = nil
        try await settle(window)
    }

    @MainActor func testMissingShortcutOnDevice() async throws {
        let scene = try await Self.frontScene()
        try await withShortcutDatabase { db in
            try await seedMissingShortcut(db)
            let model = LedgerHomeModel(database: db)
            model.syncStatus.online = false
            await model.refresh()
            model.select(.settings)
            model.settingsDestination = .shortcuts
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(
                rootView: LedgerShell(model: model, publishShortcuts: false))
            let previous = scene.keyWindow
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                previous?.makeKey()
            }
            XCTAssertEqual(model.input?.shortcutCount, 1)
            XCTAssertEqual(model.homeMenu, [])
            try await self.record("77-已删除账本快捷方式失效", window, model)
        }
    }

    @MainActor private func recordOtherSettings(_ window: UIWindow, _ model: LedgerHomeModel) async throws {
        let state = model.preferences
        model.settingsDestination = .about
        XCTAssertEqual(LedgerRelease.history.first?.version, "7.7.1")
        try await record("78-关于和更新日志深色", window, model)
        state.changeAppearance(.mode(.light))
        await state.finishSettingsWrites()
        try await record("79-个人记账本版本和日期浅色", window, model)
        model.settingsDestination = nil
    }

    @MainActor func testCloudControlsOnDevice() async throws {
        let (model, server) = try await settingsFixture()
        let state = model.preferences
        model.settingsDestination = nil
        let scene = try await Self.frontScene()
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: GeometryReader { area in
                SettingsView(model: model, state: state, safe: area.safeAreaInsets)
                    .ignoresSafeArea(.container, edges: .vertical)
            }.buttonStyle(.plain).foregroundStyle(Color.ink))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKey()
        }
        try await record("80-精简设置", window, model)
        model.settingsDestination = .security
        await state.drafts()
        try await record("81-后台检查前", window, model)
        await server.hold("/auth/me")
        let session = Task { await state.tick(now: .now) }
        try await server.waitUntilHeld()
        XCTAssertFalse(state.busy)
        try await record("82-后台校验账号期间", window, model)
        await server.resume()
        await session.value
        await server.hold("/sync/version")
        let version = Task { await state.tick(now: .now) }
        try await server.waitUntilHeld()
        XCTAssertFalse(state.busy)
        try await record("83-后台检查版本期间", window, model)
        await server.resume()
        await version.value
        try await record("84-后台检查完成", window, model)
        await server.hold("/sync/pull")
        state.start(.sync)
        try await server.waitUntilHeld()
        XCTAssertEqual(state.job, .sync)
        try await record("85-手动同步期间", window, model)
        await server.resume()
        await state.finishJob()
        XCTAssertFalse(state.busy)
    }

    @MainActor func testOnboardingOnDevice() async throws {
        let scene = try await Self.frontScene()
        try await withFirstRun { _, model, url in
            let state = try XCTUnwrap(model.onboarding)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(
                rootView: LedgerShell(model: model, publishShortcuts: false))
            window.overrideUserInterfaceStyle = .light
            let previous = scene.keyWindow
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                previous?.makeKey()
            }
            try await self.record("86-欢迎页浅色", window, model)
            window.overrideUserInterfaceStyle = .dark
            try await self.record("87-欢迎页深色", window, model)
            window.overrideUserInterfaceStyle = .light
            state.show(.create)
            try await self.record("88-首本默认名称", window, model)
            state.name = " "
            await state.create()
            try await self.record("89-首本空名称提示", window, model)
            state.show(.auth)
            try await self.record("90-首启登录", window, model)
            state.show(.auth, registering: true)
            try await self.record("91-首启注册", window, model)
            state.form.username = "demo"
            state.form.password = "12345678"
            await state.signIn()
            XCTAssertEqual(state.loginError, "请填写注册邀请码")
            try await self.record("92-缺少邀请码", window, model)
            state.show(.restore)
            try await self.record("93-文件与账号恢复", window, model)
            try firstRunFixture().write(to: url)
            await state.pick(.success(url))
            XCTAssertNotNil(state.backup)
            try await self.record("94-恢复凭据默认关闭", window, model)
            state.backup = nil
            try await Task.sleep(for: .milliseconds(500))
            state.show(.create)
            state.name = "个人生活"
            await state.create()
            XCTAssertNil(model.onboarding)
            XCTAssertEqual(model.book?.name, "个人生活")
            try await self.record("95-首本建成进入首页", window, model)
        }
    }

    // Drive the production pan handler in the mounted app, with real hit testing
    // and menu configuration. These are two intermediate frames before release.
    @MainActor private func reviewDrag(_ bar: NativeBottomBarView, _ window: UIWindow, _ model: LedgerHomeModel)
        async throws
    {
        let rail = LedgerTabRail(
            width: bar.bounds.width, reversed: bar.effectiveUserInterfaceLayoutDirection == .rightToLeft)
        let lens = try XCTUnwrap(Self.find("native-bottom-bar-lens", in: bar))
        let stats = try XCTUnwrap(Self.find("native-bottom-bar-stats", in: bar) as? UIButton)
        let add = try XCTUnwrap(Self.find("native-bottom-bar-add", in: bar) as? UIButton)
        XCTAssertEqual(stats.menu?.children.map { $0.title }, ["统计", "AI 助手"])
        XCTAssertFalse(stats.showsMenuAsPrimaryAction)
        XCTAssertEqual(add.menu?.children.map { $0.title }, ["添加支出", "添加收入"])
        XCTAssertTrue(add.showsMenuAsPrimaryAction)
        let pan = try XCTUnwrap(bar.gestureRecognizers?.compactMap { $0 as? UIPanGestureRecognizer }.first)
        XCTAssertTrue(pan.isEnabled && pan.cancelsTouchesInView)
        let home = CGPoint(x: rail.center(.home), y: 32)
        let hit = try XCTUnwrap(window.hitTest(bar.convert(home, to: window), with: nil))
        XCTAssertTrue(hit.isDescendant(of: bar))
        XCTAssertEqual(lens.center.x, home.x, accuracy: 0.5)
        bar.track(.began, at: home, velocity: 250)
        let first = CGPoint(x: home.x + (rail.center(.stats) - home.x) * 0.73, y: 32)
        bar.track(.changed, at: first, velocity: 840)
        try await record("96-底栏拖向统计", window, model)
        XCTAssertEqual(lens.center.x, first.x, accuracy: 0.5)
        XCTAssertEqual(model.tab, .home)
        let second = CGPoint(x: rail.center(.ledgers), y: 32)
        bar.track(.changed, at: CGPoint(x: bar.bounds.midX, y: 32), velocity: 540)
        bar.track(.changed, at: second, velocity: 380)
        try await record("97-底栏滑过加号", window, model)
        XCTAssertEqual(lens.center.x, second.x, accuracy: 0.5)
        XCTAssertEqual(model.tab, .home)
        XCTAssertNil(model.overlay)
        bar.track(.cancelled, at: second, velocity: 0)
        try await settle(window)
        XCTAssertEqual(lens.center.x, home.x, accuracy: 0.5)
        XCTAssertEqual(model.tab, .home)
    }

    @MainActor private static func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for child in view.subviews {
            if let match = find(id, in: child) { return match }
        }
        return nil
    }

    // Model-driven reviews do not tap a UIAlertAction. Finish the system dismissal
    // before asking the same host to present another confirmation.
    @MainActor private func settle(_ window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        CATransaction.flush()
        try await Task.sleep(for: .milliseconds(800))
    }

    @MainActor private func record(_ name: String, _ window: UIWindow, _ model: LedgerHomeModel) async throws {
        try await settle(window)
        window.layoutIfNeeded()
        XCTAssertNil(model.errorMessage)
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        if ["51", "52", "53", "54"].contains(String(name.prefix(2))) {
            // These light-mode list screens must no longer have the editor's
            // full-screen dimming layer. Check the rendered top inset, not just the model.
            let raster = try XCTUnwrap(image.cgImage)
            let swatch = try XCTUnwrap(
                raster.cropping(to: CGRect(x: raster.width / 2, y: 12, width: 8, height: 8)))
            let sample = try XCTUnwrap(
                CGContext(
                    data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            sample.draw(swatch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let luminance = try XCTUnwrap(sample.data).load(as: UInt8.self)
            if name.hasPrefix("51-") || name.hasPrefix("52-") {
                XCTAssertLessThan(luminance, 210, "自动记录表单没有显示，场景 " + name)
            } else {
                XCTAssertGreaterThan(luminance, 210, "自动记录编辑器仍遮挡列表，场景 " + name)
            }
        }
        let file = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
        file.name = name
        file.lifetime = .keepAlways
        add(file)
    }
}
