import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

private let exportTime: Int64 = 1_791_691_200_000

@MainActor private func withDeviceSettings(
    _ test: @MainActor (LedgerDatabase) async throws -> Void
) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("本机设置和合成数据导出不得访问网络")
            throw LedgerFailure.unavailable
        })
    let report = try await db.stage(from: HomeReviewSource(assistant: true, pendingIcon: true))
    try await db.activate(report)
    try await test(db)
}

extension LedgerDatabase {
    fileprivate func seedExportSecrets() throws {
        let dataset = try activeID()
        var settings = try rawSettings(dataset)
        settings["authMode"] = .string("authenticated")
        settings["authSession"] = .object([
            "token": .string("fake-session-credential"), "user": .object(["id": .string("example-user")]),
            "logoutAfter": .string("permanent"),
        ])
        settings["webdavUrl"] = .string("https://example.invalid/fake-path-credential")
        settings["webdavPass"] = .string("fake-webdav-credential")
        settings["webdavUser"] = .string("fake-webdav-user")
        settings["cfConfig"] = .object(["apiToken": .string("fake-cf-credential")])
        settings["futurePrivateConfig"] = .object(["key": .string("fake-future-credential")])
        settings["aiConfig"] = .object([
            "apiKey": .string("fake-ai-credential"), "model": .string(AssistantChoice.pro.rawValue),
        ])
        try putSettings(settings, dataset: dataset)
        let log: Fields = [
            "id": .string("log"), "timestamp": .number(123), "status": .string("failure"),
            "file": .string("fake-path-credential"), "message": .string("fake-session-credential"),
        ]
        try storage.save(dataset, .backupLogs, SourceRecord(id: "log", value: log))
    }
    fileprivate func reviewContext() throws -> JSONExportContext {
        try JSONExportContext(
            scope: settingsScope(), ledgerID: "life", order: ["trade", "life"],
            date: exportTime, period: .week, online: false, syncing: false,
            lastError: "fake-message-credential")
    }
}

@Test func releaseHistoryKeepsOriginalSequence() {
    let history = LedgerRelease.history
    #expect(history.count == 42)
    #expect(history.flatMap(\.content).count == 162)
    #expect(Set(history.map(\.version)).count == history.count)
    #expect(history.first?.version == "7.7.1" && history.first?.date == "2026/10/11")
    #expect(history.last?.version == "1.2.3")
}

@Test @MainActor func jsonDefaultThenCompleteThenDefaultAgain() async throws {
    try await withDeviceSettings { db in
        try await db.seedExportSecrets()
        let context = try await db.reviewContext()
        let before = try await db.localSettings()
        let queue = try await db.rows(.syncQueue)
        let standard = try await db.exportJSON(context, at: exportTime, zone: .gmt)
        let complete = try await db.exportJSON(context, mode: .complete, at: exportTime, zone: .gmt)
        let again = try await db.exportJSON(context, at: exportTime, zone: .gmt)
        #expect(standard.filename == "ledger_backup_20261011_0400.json" && again.data == standard.data)
        let text = String(decoding: standard.data, as: UTF8.self)
        #expect(!text.contains("fake-") && !text.contains("example-user"))
        let data = try JSONDecoder().decode(Fields.self, from: standard.data)
        let settings = try #require(data["settings"]?.object)
        for key in ["webdavUrl", "webdavUser", "webdavPass", "authSession", "cfConfig", "futurePrivateConfig"] {
            #expect(settings[key] == nil)
        }
        #expect(settings["authMode"] == .string("guest") && settings["aiConfig"]?.object?["apiKey"] == nil)
        #expect(settings["aiConfig"]?.object?["model"] == .string(AssistantChoice.pro.rawValue))
        #expect(data["backupLogs"]?.array?.first?.object?["message"] == nil && data["lastSyncError"] == nil)
        let full = try JSONDecoder().decode(Fields.self, from: complete.data)
        let fullSettings = try #require(full["settings"]?.object)
        for key in ["authSession", "webdavUrl", "webdavUser", "webdavPass", "cfConfig", "futurePrivateConfig"] {
            #expect(fullSettings[key] == before[key])
        }
        #expect(fullSettings["aiConfig"]?.object?["apiKey"] == .string("fake-ai-credential"))
        #expect(full["lastSyncError"] == .string("fake-message-credential"))
        #expect(full["transactions"] == data["transactions"])
        let after = try await db.localSettings()
        let remaining = try await db.rows(.syncQueue)
        #expect(after == before && remaining == queue)
    }
}

@Test @MainActor func jsonIncludesAppStateAcrossBooksButNoLocalTables() async throws {
    try await withDeviceSettings { db in
        try await db.apply(
            [
                LocalEdit(
                    .transactions, id: "bus-removed",
                    changes: [
                        "ledgerId": .string("life"), "isDeleted": .bool(true),
                    ])
            ], at: exportTime)
        let context = try await db.reviewContext()
        for mode in [JSONExportMode.standard, .complete] {
            let export = try await db.exportJSON(context, mode: mode, at: exportTime)
            let state = try JSONDecoder().decode(Fields.self, from: export.data)
            #expect(state.list("ledgers").map { $0.text("id") } == ["trade", "life"])
            #expect(state["currentLedgerId"] == .string("life") && state["timeRange"] == .string("week"))
            #expect(state["currentDate"]?.millis == exportTime && state.list("updateLogs").count == 42)
            let rows = state.list("transactions")
            #expect(rows.count == export.count && !rows.contains { $0.text("id") == "bus-removed" })
            #expect(rows.contains { $0.text("ledgerId") == "trade" })
            let coffee = try #require(rows.first { $0.text("id") == "coffee" })
            #expect(coffee["attachments"] == .array([.string("review-icon")]))
            for key in [
                "aiConversations", "aiMessages", "syncQueue", "images", "pending_uploads", "devicePreferences",
            ] {
                #expect(state[key] == nil)
            }
            #expect(!String(decoding: export.data, as: UTF8.self).contains("review-chat"))
        }
    }
}

@Test @MainActor func oldResetAndExportRequestsCannotFollowAccountChange() async throws {
    try await withDeviceSettings { db in
        let guest = try await db.reviewContext()
        try await db.seedExportSecrets()
        do {
            _ = try await db.exportJSON(guest, mode: .complete, at: exportTime)
            Issue.record("不应导出另一个会话")
        } catch let failure as LedgerFailure { #expect(failure == .sourceChanged) }
        do {
            try await db.logoutAndReset(matching: guest.scope)
            Issue.record("不应使用旧确认重置新账号")
        } catch let failure as LedgerFailure { #expect(failure == .sourceChanged) }
        let rows = try await db.rows(.ledgers)
        #expect(rows.count == 2)
    }
}

@Test @MainActor func settingsOnlySharesSecretsAfterSeparateConfirmation() async throws {
    try await withDeviceSettings { db in
        try await db.seedExportSecrets()
        let home = LedgerHomeModel(database: db)
        home.syncStatus.online = false
        await home.refresh()
        home.select(.settings)
        let state = home.preferences
        state.navigate(.export)
        let scope = try #require(state.exportOptions)
        state.exportOptions = nil
        state.confirmation = .fullExport(scope)
        #expect(state.jsonShare == nil && !state.busy)
        state.confirmation = nil
        #expect(state.jsonShare == nil)
        state.confirm(.fullExport(scope))
        await state.finishJob()
        let fullURL = try #require(state.jsonShare?.url)
        let fullText = try String(contentsOf: fullURL, encoding: .utf8)
        #expect(fullText.contains("fake-session-credential"))
        state.jsonShare = nil
        state.start(.export(.standard, scope))
        await state.finishJob()
        let nextURL = try #require(state.jsonShare?.url)
        let nextText = try String(contentsOf: nextURL, encoding: .utf8)
        #expect(!nextText.contains("fake-") && nextURL != fullURL)
        home.select(.home)
        #expect(state.jsonShare == nil)
    }
}

@Test @MainActor func jsonShareOwnsOnlyTheTemporaryFile() async throws {
    try await withDeviceSettings { db in
        let context = try await db.reviewContext()
        let export = try await db.exportJSON(context, at: exportTime)
        var file: LedgerShareFile? = try await LedgerShareFile.prepare(export)
        let url = try #require(file?.url)
        let data = try Data(contentsOf: url)
        #expect(data == export.data)
        file = nil
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

@Test @MainActor func debugPreferenceDefersActivationWithoutEnqueueing() async throws {
    try await withDeviceSettings { db in
        let home = LedgerHomeModel(database: db)
        await home.refresh()
        home.select(.settings)
        let state = home.preferences
        let before = try await db.rows(.syncQueue)
        state.start(.debug(true))
        await state.finishJob()
        guard case .refreshDebug = state.confirmation else {
            Issue.record("未提供立即刷新选项")
            return
        }
        state.confirmation = nil
        #expect(!state.diagnostics.enabled && home.settings["debugMode"]?.flag == true)
        let reopened = LedgerHomeModel(database: db)
        await reopened.refresh()
        #expect(reopened.preferences.diagnostics.enabled)
        reopened.select(.settings)
        reopened.preferences.start(.debug(false))
        await reopened.preferences.finishJob()
        #expect(!reopened.preferences.diagnostics.enabled)
        let after = try await db.rows(.syncQueue)
        let settings = try await db.localSettings()
        #expect(settings["debugMode"] == .bool(false) && before == after)
    }
}

@Test @MainActor func diagnosticsAreBoundedAndSessionLocal() {
    let state = DeviceDiagnostics()
    state.append(.offline)
    #expect(state.records.isEmpty)
    state.start()
    for _ in 0..<110 { state.append(.refresh) }
    state.append(.online)
    #expect(state.records.count == 100 && state.records.first?.event == .online)
    state.showing = true
    state.stop()
    #expect(!state.showing && !state.enabled && state.records.isEmpty)
}

@Test @MainActor func settingsResetNeedsSeparateConfirmationAndReturnsToFirstRun() async throws {
    try await withDeviceSettings { db in
        let home = LedgerHomeModel(database: db)
        home.syncStatus.online = false
        await home.refresh()
        home.select(.settings)
        let state = home.preferences
        state.navigate(.export)
        #expect(state.exportOptions != nil && state.jsonShare == nil)
        state.exportOptions = nil
        state.requestReset()
        let request = try #require(state.confirmation)
        #expect(request.title != SettingsModel.Confirmation.logout.title)
        #expect(request.message?.contains("未同步数据会丢失") == true)
        state.confirmation = nil
        let untouched = try await db.rows(.ledgers)
        #expect(untouched.count == 2)
        state.requestReset()
        state.confirm(try #require(state.confirmation))
        await state.finishJob()
        #expect(home.settings["isFirstRun"] == .bool(true) && home.book == nil && home.homeMenu == [])
        #expect(state.jsonShare == nil && !state.diagnostics.enabled)
        for table in LocalTable.allCases where table != .settings {
            let records = try await db.rows(table)
            #expect(records.isEmpty)
        }
        let fresh = try await db.localSettings()
        #expect(fresh["authMode"] == .string("guest") && fresh["authSession"] == nil && fresh["aiConfig"] == nil)
    }
}
