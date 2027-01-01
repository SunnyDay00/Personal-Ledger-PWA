import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

@MainActor func withFirstRun(
    send: @escaping LedgerTransfer = { _ in
        Issue.record("本地首启和文件恢复不能访问网络")
        throw LedgerFailure.unavailable
    },
    _ run: @MainActor (LedgerDatabase, LedgerHomeModel, URL) async throws -> Void
) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(directory: folder, testKey: SymmetricKey(size: .bits256), transfer: send)
    try await db.prepareConfirmedNewInstallation()
    let home = LedgerHomeModel(database: db)
    home.syncStatus.online = false
    await home.refresh()
    try await run(db, home, folder.appendingPathComponent("sample.json"))
}

// Synthetic, non-routable credentials. These values must never be displayed in review attachments.
func firstRunFixture() -> Data {
    Data(
        #"""
        {
          "currentLedgerId":"life",
          "ledgers":[{"id":"spare","name":"备用"},{"id":"life","name":"日常"}],
          "categories":[{"id":"food","ledger_id":"life","name":"饮食","type":"expense"}],
          "transactions":[{"id":"t","ledger_id":"life","category_id":"food","type":"expense",
            "amount":1.25,"date":1711500000000,"attachments":["k"]}],
          "settings":{
            "authSession":{"token":"sample-token","user":{"id":"old","username":"sample"}},
            "authMode":"authenticated","cfConfig":{"key":"sample-worker"},"debugMode":true,
            "webdavUrl":"https://example.invalid","webdavUser":"sample","webdavPass":"sample-password",
            "backupAutoEnabled":true,"enableCloudSync":true,"lastSyncVersion":123,
            "aiConfig":{"apiKey":"sample-key","dataConsentAt":123,"updatedAt":123}
          }
        }
        """#.utf8)
}

@Test @MainActor func firstBookFinishesOnlyOnceAndSurvivesRefresh() async throws {
    try await withFirstRun { db, home, _ in
        let state = try #require(home.onboarding)
        #expect(state.screen == .intro && state.name == "个人生活")
        state.show(.create)
        state.name = "   "
        await state.create()
        #expect(state.createError == "请输入账本名称" && home.book == nil)
        state.name = "  旅行  "
        state.show(.intro)
        state.show(.create)
        await state.create()
        #expect(home.onboarding == nil && home.book?.name == "  旅行  ")
        let id = try #require(home.book?.id)
        do {
            try await db.createFirstLedger(name: "重复", matching: state.scope, at: Date.now.ms)
            Issue.record("首启已完成")
        } catch LedgerFailure.sourceChanged {}
        do {
            try await db.prepareConfirmedNewInstallation()
            Issue.record("不得覆盖已有数据集")
        } catch LedgerFailure.sourceChanged {}
        await home.refresh()
        #expect(home.book?.id == id && home.settings["isFirstRun"] == .bool(false))
        let books = try await db.rows(.ledgers)
        let categories = try await db.rows(.categories)
        let jobs = try await db.rows(.syncQueue)
        #expect(books.count == 1 && categories.count == 56 && jobs.count == 57)
        #expect(books.first?["displayCurrency"] == .string("CNY"))
        #expect(books.first?["themeColor"] == .string("#007AFF"))
    }
}

@Test @MainActor func pendingUpgradeCannotBeReplacedWithAnEmptyGuest() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let db = try LedgerDatabase(directory: folder, testKey: SymmetricKey(size: .bits256))
    let report = try await db.stage(from: HomeReviewSource())
    do {
        try await db.prepareConfirmedNewInstallation()
        Issue.record("待核对旧数据存在时不能重新初始化")
    } catch LedgerFailure.busy {}
    try await db.activate(report)
    let home = LedgerHomeModel(database: db)
    home.syncStatus.online = false
    await home.refresh()
    #expect(home.onboarding == nil && home.book != nil)
}

private actor SetupServer {
    enum Reply { case existing, empty, unavailable, incomplete }
    let reply: Reply
    var calls: [String] = []
    init(_ reply: Reply) { self.reply = reply }

    func receive(_ request: URLRequest) throws -> LedgerResponse {
        let url = try #require(request.url)
        calls.append(url.path)
        switch url.path {
        case "/auth/login", "/auth/register":
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            if url.path == "/auth/register" {
                let data = try #require(request.httpBody)
                let fields = try JSONDecoder().decode(Fields.self, from: data)
                #expect(fields["inviteCode"] == .string("sample-code"))
            }
            let json =
                #"{"user":{"id":"u","username":"demo"},"token":"sample","expiresAt":4102444800000,"logoutAfter":"permanent"}"#
            return LedgerResponse(status: 200, data: Data(json.utf8))
        case "/sync/pull":
            #expect(request.httpMethod == "GET" && url.query == "since=0")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample")
            if reply == .unavailable { return LedgerResponse(status: 503, data: Data()) }
            if reply == .incomplete { return LedgerResponse(status: 200, data: Data(#"{"version":1}"#.utf8)) }
            let books = reply == .existing ? #"[{"id":"cloud","name":"云端账本","updated_at":5}]"# : "[]"
            let json =
                #"{"version":1,"ledgers":\#(books),"categories":[],"transactions":[],"groups":[],"settings":null}"#
            return LedgerResponse(status: 200, data: Data(json.utf8))
        default:
            Issue.record("首次登录只应验证身份并拉取")
            throw LedgerFailure.invalidRecord
        }
    }
}

@Test @MainActor func accountSetupWaitsForTheFullPull() async throws {
    for reply in [SetupServer.Reply.existing, .empty, .unavailable, .incomplete] {
        let server = SetupServer(reply)
        let send: LedgerTransfer = { try await server.receive($0) }
        try await withFirstRun(send: send) { db, home, _ in
            let state = try #require(home.onboarding)
            let register = reply == .empty || reply == .incomplete
            state.show(.auth, registering: register)
            state.form.username = "demo"
            state.form.password = "12345678"
            if register {
                await state.signIn()
                #expect(state.loginError == "请填写注册邀请码")
                state.form.invite = " sample-code "
            }
            await state.signIn()
            let calls = await server.calls
            #expect(calls == [register ? "/auth/register" : "/auth/login", "/sync/pull"])
            let rows = try await db.rows(.ledgers)
            let jobs = try await db.rows(.syncQueue)
            let settings = try await db.localSettings()
            if reply == .unavailable || reply == .incomplete {
                #expect(rows.isEmpty && jobs.isEmpty && settings["authSession"] == nil)
                #expect(home.onboarding === state && state.loginError != nil && !state.busy)
                if register { #expect(state.loginError?.contains("请切换到登录") == true) }
                state.show(.intro)
                #expect(state.form.password.isEmpty)
            } else {
                #expect(home.onboarding == nil && settings["authSession"] != nil && rows.count == 1)
                #expect(home.book?.name == (register ? "个人生活" : "云端账本"))
                #expect(jobs.count == (register ? 57 : 0))
            }
        }
    }
}

@Test @MainActor func backupConsentIsIndependentAndNeverRestoresALogin() async throws {
    for (dav, ai) in [(false, false), (true, false), (false, true), (true, true)] {
        try await withFirstRun { db, home, url in
            let state = try #require(home.onboarding)
            state.show(.restore)
            try firstRunFixture().write(to: url)
            await state.pick(.success(url))
            let backup = try #require(state.backup)
            #expect(backup.hasWebDAV && backup.hasAIKey)
            #expect(String(reflecting: backup) == "FirstRunBackup")
            let before = try await db.rows(.ledgers)
            #expect(before.isEmpty)
            // Confirmation applies to the exact bytes already reviewed.
            try Data("{}".utf8).write(to: url)
            await state.confirm(backup, webDAV: dav, aiKey: ai)
            let settings = try await db.localSettings()
            #expect(home.onboarding == nil && home.book?.id == "life")
            #expect(settings["authSession"] == nil && settings["authMode"] == .string("guest"))
            #expect(settings["cfConfig"] == nil && settings["lastSyncVersion"] == .number(0))
            #expect(settings["backupAutoEnabled"] == .bool(false) && settings["enableCloudSync"] == .bool(false))
            #expect(settings["debugMode"] == .bool(false))
            #expect(settings["webdavUrl"] == .string(dav ? "https://example.invalid" : ""))
            #expect(settings["webdavUser"] == .string(dav ? "sample" : ""))
            #expect(settings["webdavPass"] == .string(dav ? "sample-password" : ""))
            let config = try await db.assistantConfiguration()
            #expect(config.key == (ai ? "sample-key" : "") && config.consentAt == nil)
            let rows = try await db.rows(.transactions)
            #expect(rows.first?["ledgerId"] == .string("life"))
            #expect(rows.first?["attachments"] == .array([.string("k")]))
            if ai {
                let editor = AssistantSettingsModel(home: home, database: db)
                await editor.load()
                #expect(editor.saved && editor.canSave)
                await editor.save()
                #expect(editor.confirmation == .consent)
                await editor.confirm(.consent, for: editor.draftID)
                let approved = try await db.assistantConfiguration()
                #expect(approved.consentAt != nil && !editor.canSave)
            }
        }
    }
}

@Test @MainActor func standardAndCompleteExportsAreReadableByFirstRun() async throws {
    try await withFirstRun { db, home, _ in
        let scope = try #require(home.onboarding?.scope)
        let file = try await db.prepareFirstRunBackup(firstRunFixture(), matching: scope)
        let time = Date.now.ms
        try await db.restoreFirstRunBackup(file, includeWebDAV: true, includeAIKey: true, at: time)
        let current = try await db.settingsScope()
        let context = JSONExportContext(
            scope: current, ledgerID: "life", order: ["life", "spare"], date: time,
            period: .week, online: false, syncing: false, lastError: nil)
        let standard = try await db.exportJSON(context, at: time)
        let full = try await db.exportJSON(context, mode: .complete, at: time)
        for (bytes, complete) in [(standard.data, false), (full.data, true)] {
            try await db.logoutAndReset()
            let fresh = try await db.settingsScope()
            let value = try await db.prepareFirstRunBackup(bytes, matching: fresh)
            #expect(value.hasAIKey == complete && value.hasWebDAV == complete)
            try await db.restoreFirstRunBackup(value, at: time)
            let settings = try await db.localSettings()
            let rows = try await db.rows(.transactions)
            let ai = try await db.assistantConfiguration()
            #expect(rows.count == 1 && rows.first?["attachments"] == .array([.string("k")]))
            #expect(settings["webdavPass"] == .string("") && ai.key.isEmpty && settings["authSession"] == nil)
        }
    }
}

@Test @MainActor func dismissedAndStaleBackupsCannotReplaceANewerDataset() async throws {
    try await withFirstRun { db, home, url in
        let state = try #require(home.onboarding)
        state.show(.restore)
        await state.pick(.failure(CocoaError(.userCancelled)))
        #expect(home.errorMessage == nil)
        try firstRunFixture().write(to: url)
        await state.pick(.success(url))
        let old = try #require(state.backup)
        state.backup = nil
        await state.confirm(old, webDAV: true, aiKey: true)
        let before = try await db.rows(.ledgers)
        #expect(before.isEmpty)
        try await db.logoutAndReset()
        do {
            try await db.restoreFirstRunBackup(old, at: Date.now.ms)
            Issue.record("旧文件确认不能跨数据集生效")
        } catch LedgerFailure.sourceChanged {}
        await home.refresh()
        #expect(home.onboarding !== state && home.book == nil)
    }
}

@Test @MainActor func restoreRollsBackInvalidRecordsAndAllowsRetry() async throws {
    try await withFirstRun { db, home, url in
        let state = try #require(home.onboarding)
        state.show(.restore)
        for json in [
            #"{"ledgers":[{"id":"b","name":"重复"},{"id":"b","name":"重复"}]}"#,
            #"{"ledgers":[{"id":"b","name":"损坏"}],"transactions":[{"id":"x","amount":2,"date":3,"type":"expense","attachments":[42]}]}"#,
        ] {
            try Data(json.utf8).write(to: url)
            await state.pick(.success(url))
            let rows = try await db.rows(.ledgers)
            let queue = try await db.rows(.syncQueue)
            let settings = try await db.localSettings()
            #expect(rows.isEmpty && queue.isEmpty && settings["isFirstRun"] == .bool(true))
            #expect(home.errorMessage != nil && state.backup == nil)
            home.errorMessage = nil
        }
        let clean = #"{"ledgers":[{"id":"ok","name":"日常"}],"settings":{"authSession":{"token":"old"}}}"#
        try Data(clean.utf8).write(to: url)
        await state.pick(.success(url))
        let settings = try await db.localSettings()
        #expect(settings["authSession"] == nil && home.book?.id == "ok" && home.onboarding == nil)
    }
}
