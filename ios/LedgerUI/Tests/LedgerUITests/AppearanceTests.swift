import CryptoKit
import Foundation
import Testing
import UIKit

@testable import LedgerCore
@testable import LedgerUI

@MainActor private func withAppearance(
    _ body: @MainActor (LedgerDatabase, LedgerHomeModel) async throws -> Void
) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("个性化设置验收不得发出网络请求")
            throw LedgerFailure.unavailable
        })
    let report = try await db.stage(from: HomeReviewSource())
    try await db.activate(report)
    let model = LedgerHomeModel(database: db)
    model.syncStatus.online = false
    await model.refresh()
    model.select(.settings)
    try await body(db, model)
}

extension LedgerDatabase {
    fileprivate func failAppearanceSave() throws {
        try storage.run(
            """
            CREATE TEMP TRIGGER fail_setting BEFORE UPDATE ON records
            WHEN OLD.collection='settings' AND OLD.record_id='main'
            BEGIN SELECT RAISE(ABORT,'test'); END
            """)
    }
}

@Test func appearanceDefaultsAndOriginalChoices() {
    let defaults = LedgerAppearance([:])
    #expect(defaults.mode == .auto && defaults.mode.summary == "跟随系统")
    #expect(LedgerAppearance.Mode.allCases.map(\.title) == ["自动", "浅色", "深色"])
    #expect(defaults.selectedColor == "#007AFF")
    #expect(defaults.layout.height == 40 && defaults.layout.columns == 5)
    #expect(defaults.haptics && defaults.sound && defaults.strength == 2)
    #expect(!defaults.layout.highContrast)
    #expect(LedgerEditor.themes.count == 8)
    #expect(defaults.patch(.color("#FFFFFF")).isEmpty)
    #expect(defaults.patch(.mode(.auto)).isEmpty)
    #expect(defaults.patch(.color("#AF52DE")) == ["customThemeColor": .string("#AF52DE")])
}

@Test func appearanceLayoutRangeAndValidation() {
    let defaults = LedgerAppearance([:])
    for height in 20...60 {
        for columns in 4...6 {
            let input: Fields = ["keypadHeight": .count(height), "categoryRows": .count(columns)]
            let layout = EntryLayout(input)
            #expect(layout.height == height && layout.columns == columns)
        }
    }
    let invalid = LedgerAppearance([
        "keypadHeight": .number(77), "categoryRows": .number(1), "themeMode": .string("other"),
    ])
    #expect(invalid.layout.height == 60 && invalid.layout.columns == 4 && invalid.mode == .auto)
    #expect(EntryLayout(["keypadHeight": .number(0), "categoryRows": .number(0)]) == defaults.layout)
    #expect(defaults.patch(.height(19)).isEmpty && defaults.patch(.height(61)).isEmpty)
    #expect(defaults.patch(.columns(3)).isEmpty && defaults.patch(.columns(7)).isEmpty)
}

@Test func appearanceFeedbackAndContrastPatchOnlySelectedFields() {
    let strong = LedgerAppearance(["hapticStrength": .number(3)])
    let off = strong.patch(.haptics(false))
    #expect(off == ["enableHaptics": .bool(false), "hapticStrength": .number(2)])
    let disabled = LedgerAppearance(off)
    #expect(disabled.patch(.strength(3)).isEmpty)
    #expect(disabled.patch(.haptics(true)) == ["enableHaptics": .bool(true), "hapticStrength": .number(2)])
    #expect(strong.patch(.strength(1)) == ["hapticStrength": .number(1)])
    #expect(strong.patch(.sound(false)) == ["enableSound": .bool(false)])
    #expect(strong.patch(.contrast(true)) == ["fontContrast": .string("high")])
    #expect(
        LedgerAppearance(["fontContrast": .string("high")]).patch(.contrast(false)) == [
            "fontContrast": .string("normal")
        ])
}

@Test @MainActor func appearanceThemePreviewAndPersistence() async throws {
    try await withAppearance { db, model in
        let original = try await db.rows(.ledgers)
        let before = try await db.localSettings()
        let state = model.preferences
        model.settingsDestination = .theme
        state.changeAppearance(.mode(.dark))
        state.changeAppearance(.color("#34C759"))
        #expect(model.themeMode == "dark" && model.tint.isEqual(UIColor(rgb: 0x34c759)))
        state.changeAppearance(.color("#5856D6"))
        state.changeAppearance(.mode(.light))
        model.settingsDestination = nil
        await state.finishSettingsWrites()
        #expect(state.pendingAppearance.isEmpty)
        let after = try await db.localSettings()
        #expect(after["customThemeColor"] == .string("#5856D6") && after["themeMode"] == .string("light"))
        #expect(after["budget"] == before["budget"] && after["authMode"] == before["authMode"])
        let books = try await db.rows(.ledgers)
        #expect(books == original)
        let reopened = LedgerHomeModel(database: db)
        await reopened.refresh()
        #expect(reopened.themeMode == "light" && reopened.book?.theme == "#5856D6")
        #expect(reopened.switchBook("trade"))
        #expect(reopened.book?.theme == "#5856D6")
        reopened.preferences.changeAppearance(.mode(.auto))
        await reopened.preferences.finishSettingsWrites()
        #expect(reopened.themeMode == "auto")
        let tasks = try await db.rows(.syncQueue)
        let history = try await db.operationHistory()
        #expect(tasks.map(\.recordID) == ["settings:main"] && history.isEmpty)
    }
}

@Test @MainActor func appearanceEmptyOverrideFollowsBookWithoutMutatingIt() async throws {
    try await withAppearance { db, _ in
        var input = try await db.homeInput()
        var book = try #require(input.selectedBook)
        book["themeColor"] = .string("#FFCC00")
        input.settings["customThemeColor"] = .string("")
        let empty = try HomeBook(book, in: input)
        #expect(empty.theme == "#FFCC00")
        input.settings["customThemeColor"] = nil
        let missing = try HomeBook(book, in: input)
        #expect(missing.theme == "#007AFF")
        input.settings["customThemeColor"] = .string("#123456")
        let legacy = try HomeBook(book, in: input)
        #expect(legacy.theme == "#123456")
    }
}

@Test @MainActor func appearanceRapidDragThenOpenEntry() async throws {
    try await withAppearance { db, model in
        let state = model.preferences
        model.settingsDestination = .layout
        for height in 20...60 { state.changeAppearance(.height(height)) }
        state.changeAppearance(.columns(4))
        state.changeAppearance(.columns(6))
        state.changeAppearance(.contrast(true))
        model.select(.home)
        let instant = try #require(model.entryInput)
        let draft = EntryDraft(input: instant, current: "life", type: .expense)
        #expect(draft.heightPercent == 60 && draft.columns == 6 && draft.highContrast)
        await state.finishSettingsWrites()
        let input = try await db.homeInput()
        let saved = EntryDraft(input: input, current: "life", type: .income)
        #expect(saved.layout == draft.layout)
        #expect(input.queued == 1)
    }
}

@Test @MainActor func appearanceIndependentPreferenceWritesSurviveNavigation() async throws {
    try await withAppearance { db, model in
        let state = model.preferences
        state.update(["defaultLedgerId": .string("trade")])
        state.changeAppearance(.color("#FF9500"))
        await Task.yield()
        state.changeAppearance(.height(23))
        state.changeAppearance(.mode(.dark))
        state.navigate(.layout)
        state.changeAppearance(.height(56))
        state.navigate(nil)
        await state.finishSettingsWrites()
        let stored = try await db.localSettings()
        #expect(stored["defaultLedgerId"] == .string("trade"))
        #expect(stored["keypadHeight"] == .number(56))
        #expect(stored["themeMode"] == .string("dark") && stored["customThemeColor"] == .string("#FF9500"))
        #expect(model.currentLedgerID == "life")
    }
}

@Test @MainActor func appearanceFailureRestoresCommittedState() async throws {
    try await withAppearance { db, model in
        let initial = try await db.localSettings()
        let before = try await db.rows(.syncQueue)
        try await db.failAppearanceSave()
        model.preferences.changeAppearance(.color("#FF2D55"))
        model.preferences.changeAppearance(.mode(.dark))
        #expect(model.appearance.mode == .dark)
        await model.preferences.finishSettingsWrites()
        let stored = try await db.localSettings()
        let after = try await db.rows(.syncQueue)
        #expect(model.preferences.pendingAppearance.isEmpty)
        #expect(stored == initial && after == before)
        #expect(model.themeMode == "auto" && model.appearance.selectedColor == "#007AFF")
        #expect(model.errorMessage == "保存设置失败")
    }
}
