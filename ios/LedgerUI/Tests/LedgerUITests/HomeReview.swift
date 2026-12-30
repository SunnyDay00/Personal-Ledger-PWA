import CryptoKit
import SwiftUI
import UIKit
import XCTest

@testable import LedgerCore
@testable import LedgerUI

/// Only the test target owns this fixture. It passes through both migration reads,
/// the database actor, and the production shell. It has no session or real user data.
@MainActor final class HomeReviewSource: LegacySource {
    let tables: [String: [SourceRecord]]
    let icon: Data

    init() throws {
        let records = try XCTUnwrap(Bundle.module.url(forResource: "HomeReview", withExtension: "json"))
        let image = try XCTUnwrap(Bundle.module.url(forResource: "ReviewImage", withExtension: "png"))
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
        tables = converted
    }

    func inventory() async throws -> Inventory {
        Inventory(
            sources: [.init(name: "FinanceDB_v9", version: 50, counts: tables.mapValues(\.count))],
            preferences: ["lastLedgerId": "life", "personal-ledger-search-history": #"["咖啡","通勤"]"#])
    }

    func page(source: String, table: String, after: String?) async throws -> [SourceRecord] {
        after == nil ? (tables[table] ?? []) : []
    }

    func chunk(source: String, table: String, id: String, offset: Int) async throws -> Data {
        guard table == "images", id == "review-icon", offset == 0 else { throw LedgerFailure.invalidRecord }
        return icon
    }

    func makeModel(directory: URL) async throws -> LedgerHomeModel {
        let db = try LedgerDatabase(directory: directory, testKey: SymmetricKey(size: .bits256))
        let report = try await db.stage(from: self)
        try await db.activate(report)
        let model = LedgerHomeModel(database: db)
        await model.refresh()
        model.setPeriod(.month, date: Date(ms: 1_791_691_200_000))
        return model
    }
}

final class HomeReview: XCTestCase {
    @MainActor func testHomeAndOverlaysOnDevice() async throws {
        guard
            let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
        else {
            throw XCTSkip("需要前台 iOS 26 应用测试宿主，未生成验收截图。")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try HomeReviewSource()
        let model = try await source.makeModel(directory: directory)
        let shell = LedgerShell(
            model: model, page: { _ in Self.unexpectedRoute() },
            overlay: { _ in Self.unexpectedRoute() })
        let host = UIHostingController(rootView: shell)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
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
    }

    @MainActor private static func unexpectedRoute() -> EmptyView {
        XCTFail("首页验收意外进入了其他页面")
        return EmptyView()
    }

    @MainActor private static func find(_ id: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for child in view.subviews {
            if let match = find(id, in: child) { return match }
        }
        return nil
    }

    @MainActor private func record(_ name: String, _ window: UIWindow, _ model: LedgerHomeModel) async throws {
        try await Task.sleep(for: .milliseconds(650))
        window.layoutIfNeeded()
        XCTAssertNil(model.errorMessage)
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        let image = renderer.image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let file = XCTAttachment(image: image)
        file.name = name
        file.lifetime = .keepAlways
        add(file)
    }
}
