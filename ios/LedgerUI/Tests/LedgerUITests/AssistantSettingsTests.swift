import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

/// Never use production networking, even if the implementation starts an unexpected request.
@MainActor private func withEditor(
    legacy: Bool = false,
    send: @escaping LedgerTransfer = { _ in
        Issue.record("打开、编辑、删除和返回均不应主动请求模型")
        throw LedgerFailure.unavailable
    },
    _ body: @MainActor (LedgerDatabase, LedgerHomeModel, AssistantSettingsModel) async throws -> Void
) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let db = try LedgerDatabase(directory: directory, testKey: SymmetricKey(size: .bits256), transfer: send)
    let report = try await db.stage(from: HomeReviewSource(assistant: legacy))
    try await db.activate(report)
    let home = LedgerHomeModel(database: db)
    await home.refresh()
    home.select(.settings)
    home.settingsDestination = .ai
    let editor = try #require(home.preferences.assistantEditor)
    await editor.load()
    try await body(db, home, editor)
}

@Test @MainActor func editorKeepsTheDraftOutOfModelChangesAndRequiresConsent() async throws {
    try await withEditor { db, home, editor in
        #expect(editor.choice == .flash && !editor.saved && !editor.canTest && !editor.canSave)
        editor.edit("  sample-only  ")
        await editor.select(.pro)
        let selected = try await db.assistantConfiguration()
        #expect(selected.choice == .pro && selected.key.isEmpty && selected.consentAt == nil)
        #expect(editor.draft == "  sample-only  " && editor.canSave)
        let before = try await db.rows(.syncQueue)
        await editor.save()
        #expect(editor.confirmation == .consent)
        let oldID = editor.draftID
        editor.confirmation = nil
        editor.edit("  another-sample  ")
        await editor.confirm(.consent, for: oldID)
        let untouched = try await db.rows(.syncQueue)
        #expect(before == untouched && !editor.saved)
        await editor.save()
        await editor.confirm(.consent, for: editor.draftID)
        let saved = try await db.assistantConfiguration()
        let approved = try #require(saved.consentAt)
        #expect(saved.key == "another-sample" && !editor.canSave && editor.saved)
        editor.edit("replacement")
        await editor.save()
        let replaced = try await db.assistantConfiguration()
        #expect(replaced.consentAt == approved && editor.confirmation == nil)
        let queue = try await db.rows(.syncQueue)
        #expect(queue.count == 1 && queue.first?["id"] == .string("settings:main"))
        #expect(home.input?.queued == 1 && home.settings["aiConfig"] == nil)
        let logs = try await db.rows(.operationLogs)
        let metadata = try canonical(logs + queue)
        #expect(!String(decoding: metadata, as: UTF8.self).contains("replacement"))
        editor.edit("discard this")
        editor.revealing = true
        home.selectAssistant(true)
        #expect(editor.draft.isEmpty && !editor.revealing && home.preferences.assistantEditor == nil)
        await home.chat.reload()
        #expect(home.chat.ready && home.chat.access?.modelName == "DeepSeek V4 Pro")
    }
}

@Test @MainActor func deletionPreservesMessagesAndClearsBothCopies() async throws {
    try await withEditor(legacy: true) { db, home, editor in
        let chats = try await db.rows(.aiConversations)
        let messages = try await db.rows(.aiMessages)
        #expect(editor.saved && chats.count == 1 && messages.count == 2)
        await editor.select(.pro)
        let previous = try await db.assistantAccess()
        let approved = try await db.acceptAssistantConsent(previous, at: Date.now.ms)
        #expect(approved.consented)
        await editor.load()
        editor.confirmation = .remove
        await editor.confirm(.remove, for: editor.draftID)
        let config = try await db.assistantConfiguration()
        let legacy = try await db.rows(.aiConfig)
        let main = try await db.localSettings()
        #expect(config.choice == .pro && config.key.isEmpty && config.consentAt == nil)
        #expect(legacy.first?["apiKey"] == .string("") && legacy.first?["dataConsentAt"] == nil)
        #expect(main["aiConfig"]?.object == legacy.first)
        let afterChats = try await db.rows(.aiConversations)
        let afterMessages = try await db.rows(.aiMessages)
        #expect(chats == afterChats && messages == afterMessages)
        #expect(!editor.saved && !editor.canSave && !editor.canTest)
        home.select(.home)
        #expect(home.settingsDestination == nil && editor.draft.isEmpty)
        do {
            _ = try await db.acceptAssistantConsent(approved, at: Date.now.ms)
            Issue.record("旧对话的确认不应恢复已删除的密钥")
        } catch let error as LedgerFailure { #expect(error == .sourceChanged) }
    }
}

@Test @MainActor func staleAssistantFormCannotOverwriteAnotherEdit() async throws {
    try await withEditor { db, _, editor in
        let original = try await db.assistantConfiguration()
        editor.edit("old-draft")
        await editor.save()
        _ = try await db.changeAssistantConfiguration(
            .saveKey("new", consent: true), replacing: original, at: Date.now.ms)
        await editor.confirm(.consent, for: editor.draftID)
        let latest = try await db.assistantConfiguration()
        #expect(latest.key == "new" && editor.notice?.success == false)
        #expect(!editor.revealing && !editor.canSave)
        #expect(!String(reflecting: latest).contains("new"))
    }
}

@Test @MainActor func testOnlyReadsAvailableModelsForTheUnsavedKey() async throws {
    let respond: LedgerTransfer = { request in
        #expect(request.url?.absoluteString == "https://api.deepseek.com/models")
        #expect(request.httpMethod == "GET" && request.httpBody == nil)
        #expect(request.timeoutInterval == 20)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample-only")
        let body = #"{"data":[{"id":"deepseek-v4-flash"}]}"#
        return LedgerResponse(status: 200, data: Data(body.utf8))
    }
    try await withEditor(send: respond) { db, _, editor in
        editor.edit("  sample-only  ")
        let check = try #require(editor.test())
        await check.value
        #expect(editor.notice?.success == true && !editor.saved && !editor.testing)
        let queue = try await db.rows(.syncQueue)
        #expect(queue.isEmpty)
        await editor.select(.pro)
        let second = try #require(editor.test())
        await second.value
        #expect(editor.notice?.text == "连接成功，但账户当前不可用模型 deepseek-v4-pro")
        let saved = try await db.assistantConfiguration()
        #expect(saved.key.isEmpty && saved.consentAt == nil)
    }
}

@Test @MainActor func editedOrClosedProbeCannotReportTheWrongKey() async throws {
    let respond: LedgerTransfer = { _ in
        LedgerResponse(status: 401, data: Data("do-not-display-server-body".utf8))
    }
    try await withEditor(send: respond) { _, home, editor in
        editor.edit("sample-only")
        let refused = try #require(editor.test())
        await refused.value
        #expect(editor.notice?.text == AssistantClient.error(401).message)
        let obsolete = try #require(editor.test())
        editor.edit("new-draft")
        await obsolete.value
        #expect(!editor.testing && editor.notice == nil)
        let last = try #require(editor.test())
        home.settingsDestination = nil
        await last.value
        #expect(editor.draft.isEmpty && editor.notice == nil && !editor.canEdit)
    }
}

extension LedgerDatabase {
    fileprivate func applySettingsFixture(_ config: Fields, fromDAV: Bool) throws {
        let dataset = try activeID()
        let values: Fields = ["aiConfig": .object(config)]
        try storage.transaction {
            if fromDAV {
                let file = LedgerResponse(
                    status: 200, data: try canonical(["settings": LedgerValue.object(values)]))
                try mergeBackup(["settings.json": file], dataset: dataset)
            } else {
                let data: Fields = [
                    "version": .number(9), "ledgers": .array([]), "transactions": .array([]),
                    "categories": .array([]), "groups": .array([]),
                    "settings": .object([
                        "updated_at": .number(Decimal(Self.timestamp + 10000)), "data": .object(values),
                    ]),
                ]
                try mergeCloud(CloudPull(data), dataset: dataset)
            }
        }
    }
}

@Test @MainActor func oldBackupsDoNotUndoDeletion() async throws {
    try await withEditor(legacy: true) { db, _, editor in
        editor.confirmation = .remove
        await editor.confirm(.remove, for: editor.draftID)
        let removed = try await db.assistantConfiguration()
        for dav in [true, false] {
            for stamp in [removed.revision - 1, removed.revision] {
                let old: Fields = [
                    "id": .string("main"), "apiKey": .string("obsolete"),
                    "updatedAt": .number(Decimal(stamp)),
                ]
                try await db.applySettingsFixture(old, fromDAV: dav)
                let latest = try await db.assistantConfiguration()
                #expect(latest.key.isEmpty)
            }
        }
        let newer: Fields = [
            "id": .string("main"), "apiKey": .string("newer"),
            "updatedAt": .number(Decimal(removed.revision + 1)),
        ]
        try await db.applySettingsFixture(newer, fromDAV: true)
        let fetched = try await db.assistantConfiguration()
        #expect(fetched.key == "newer")
    }
}
