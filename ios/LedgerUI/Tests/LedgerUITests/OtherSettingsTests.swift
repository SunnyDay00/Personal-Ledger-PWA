import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

@Test func releaseHistoryKeepsOriginalSequence() {
    let history = LedgerRelease.history
    #expect(history.count == 42)
    #expect(history.flatMap(\.content).count == 162)
    #expect(Set(history.map(\.version)).count == history.count)
    #expect(history.first?.version == "7.7.1" && history.first?.date == "2026/10/11")
    #expect(history.last?.version == "1.2.3")
}

/// Pause a particular request without touching a live account or server.
actor SettingsProbe {
    private(set) var calls: [String] = []
    private var held: String?
    private var waiting = false

    func hold(_ path: String) { held = path }
    func resume() { held = nil }
    func waitUntilHeld() async throws {
        for _ in 0..<300 {
            if waiting { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw LedgerFailure.unavailable
    }

    func receive(_ request: URLRequest) async throws -> LedgerResponse {
        let path = request.url?.path ?? ""
        calls.append(path)
        if path == held {
            waiting = true
            defer { waiting = false }
            for _ in 0..<1000 {
                if held == nil { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard held == nil else { throw LedgerFailure.unavailable }
        }
        let response: String
        switch path {
        case "/auth/me":
            response =
                #"{"user":{"id":"u","username":"demo"},"expiresAt":4102444800000,"logoutAfter":"permanent"}"#
        case "/sync/version": response = #"{"version":0}"#
        case "/sync/pull":
            response = #"{"version":0,"ledgers":[],"transactions":[],"categories":[],"groups":[],"settings":null}"#
        default: throw LedgerFailure.unavailable
        }
        return LedgerResponse(status: 200, data: Data(response.utf8))
    }
}

extension LedgerDatabase {
    fileprivate func seedProbeSession() throws {
        let dataset = try activeID()
        var settings = try rawSettings(dataset)
        settings["authMode"] = .string("authenticated")
        settings["authSession"] = .object([
            "token": .string("sample"), "user": .object(["id": .string("u"), "username": .string("demo")]),
            "logoutAfter": .string("permanent"), "expiresAt": .number(4_102_444_800_000),
        ])
        settings["debugMode"] = .bool(true)
        settings["lastSyncVersion"] = .number(0)
        try putSettings(settings, dataset: dataset)
    }
}

@MainActor func settingsFixture() async throws -> (LedgerHomeModel, SettingsProbe) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let server = SettingsProbe()
    let db = try LedgerDatabase(
        directory: folder, testKey: SymmetricKey(size: .bits256),
        transfer: { try await server.receive($0) })
    try await HomeReviewSource().install(in: db)
    try await db.seedProbeSession()
    let model = LedgerHomeModel(database: db)
    model.syncStatus.online = true
    await model.refresh()
    model.select(.settings)
    model.settingsDestination = .security
    await model.preferences.drafts()
    return (model, server)
}

@Test @MainActor func sessionCheckKeepsDraftsAndAcceptsOneTap() async throws {
    let (home, server) = try await settingsFixture()
    let state = home.preferences
    #expect(home.settings["debugMode"] == nil)
    state.dav.url = "https://unsaved.invalid"
    state.timing.delay = 9
    await server.hold("/auth/me")
    let work = Task { await state.tick(now: .now) }
    try await server.waitUntilHeld()
    #expect(!state.busy && state.original != nil)
    await state.tick(now: .now)
    state.start(.testAccount)
    state.start(.testAccount)
    #expect(state.job == .testAccount)
    await server.resume()
    await work.value
    await state.finishJob()
    let calls = await server.calls
    #expect(calls == ["/auth/me", "/sync/version"])
    #expect(state.dav.url == "https://unsaved.invalid" && state.timing.delay == 9)
    #expect(!state.busy && home.errorMessage == "连接成功")
}

@Test @MainActor func versionProbeDoesNotDisableSyncOrDropTheTap() async throws {
    let (home, server) = try await settingsFixture()
    let state = home.preferences
    await state.tick(now: .now)
    await server.hold("/sync/version")
    let work = Task { await state.tick(now: .now) }
    try await server.waitUntilHeld()
    #expect(!state.busy && !home.syncStatus.syncing)
    state.start(.sync)
    state.start(.sync)
    #expect(state.job == .sync)
    let before = await server.calls
    #expect(before == ["/auth/me", "/sync/version"])
    await server.resume()
    await work.value
    await state.finishJob()
    let after = await server.calls
    #expect(after == ["/auth/me", "/sync/version", "/sync/pull"])
    #expect(!state.busy && home.errorMessage == "同步成功")
}

@Test @MainActor func leavingCloudPageDiscardsQueuedAction() async throws {
    let (home, server) = try await settingsFixture()
    let state = home.preferences
    await server.hold("/auth/me")
    let work = Task { await state.tick(now: .now) }
    try await server.waitUntilHeld()
    state.start(.sync)
    state.navigate(nil)
    await server.resume()
    await work.value
    await state.finishJob()
    let calls = await server.calls
    #expect(calls == ["/auth/me"])
    #expect(!state.busy && home.errorMessage == nil)
}
