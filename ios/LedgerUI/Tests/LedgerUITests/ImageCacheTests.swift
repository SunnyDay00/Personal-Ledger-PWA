import CryptoKit
import Foundation
import Testing

@testable import LedgerCore
@testable import LedgerUI

@MainActor private func withCache(
    pending: Bool = true, _ body: @MainActor (LedgerDatabase, Data) async throws -> Void
) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let db = try LedgerDatabase(
        directory: directory, testKey: SymmetricKey(size: .bits256),
        transfer: { _ in
            Issue.record("图片缓存管理不得发起网络请求")
            throw LedgerFailure.unavailable
        })
    let source = try HomeReviewSource(pendingIcon: pending)
    let report = try await db.stage(from: source)
    try await db.activate(report)
    try await body(db, source.icon)
}

extension LedgerDatabase {
    // The large-size examples exercise metadata only, without allocating hundreds of MB.
    fileprivate func seedCacheSize(_ id: String, megabytes: Int, access: Int) throws {
        let metadata: Fields = [
            "key": .string(id), "lastAccess": .count(access), "size": .count(1),
        ]
        try storage.save(
            activeID(), .images,
            SourceRecord(id: id, value: metadata, bytes: megabytes * 1_048_576, mime: "image/png"))
    }

    fileprivate func stopSecondCacheDelete() throws {
        try storage.run(
            """
            CREATE TEMP TRIGGER cache_failure BEFORE DELETE ON records
            WHEN OLD.collection='images' AND OLD.record_id='z'
            BEGIN SELECT RAISE(ABORT,'test'); END
            """)
    }

    fileprivate func useMockImageSession() throws {
        let dataset = try activeID()
        var settings = try rawSettings(dataset)
        settings["authMode"] = .string("authenticated")
        settings["authSession"] = .object([
            "token": .string("offline-only"), "expiresAt": .number(9_000_000_000_000),
            "user": .object(["id": .string("synthetic")]),
        ])
        try putSettings(settings, dataset: dataset)
    }
}

@Test func imageCacheOriginalLimitsAndDefault() {
    #expect(
        ImageCacheLimit.allCases.map(\.rawValue) == [
            52_428_800, 104_857_600, 209_715_200, 524_288_000, 1_073_741_824,
        ])
    #expect(ImageCacheLimit.allCases.map(\.label) == ["50 MB", "100 MB", "200 MB", "500 MB", "1 GB"])
    #expect(ImageCacheLimit.read([:]) == .mb200)
    #expect(ImageCacheLimit.read(["imageCacheLimit": .string("52428800")]) == .mb50)
    #expect(ImageCacheLimit.read(["imageCacheLimit": .number(-1)]) == .mb200)
}

@Test @MainActor func cacheClearLeavesOriginalQueueAndLedgerIntact() async throws {
    try await withCache { db, icon in
        let before = try await db.imageCacheStatus()
        #expect(before.count == 1 && before.bytes == Int64(icon.count))
        let transactions = try await db.rows(.transactions)
        let original = try await db.rows(.pendingUploads)
        let queue = try await db.rows(.syncQueue)
        let cleared = try await db.clearImageCache(confirmed: before)
        #expect(cleared.summary == "0 张 (0.00 MB)")
        let recovered = try await db.attachment(key: "review-icon") { _ in
            Issue.record("有本机待上传原图时不可请求远程下载")
            throw LedgerFailure.unavailable
        }
        #expect(recovered == icon)
        let after = try await db.imageCacheStatus()
        let remaining = try await db.rows(.pendingUploads)
        let current = try await db.rows(.transactions)
        let tasks = try await db.rows(.syncQueue)
        #expect(after == cleared && remaining == original && current == transactions && tasks == queue)
    }
}

@Test @MainActor func cacheClearPreservesOnlyLocalAttachment() async throws {
    try await withCache(pending: false) { db, icon in
        try await db.seedCacheSize("unused", megabytes: 1, access: 2)
        let before = try await db.imageCacheStatus()
        let after = try await db.clearImageCache(confirmed: before)
        let bytes = try await db.image(key: "review-icon")
        let pending = try await db.rows(.pendingUploads)
        #expect(after.count == 1 && after.bytes == Int64(icon.count))
        #expect(bytes == icon && pending.isEmpty)
    }
}

@Test @MainActor func cacheLimitOnlyChangesOldSettingUntilCleanup() async throws {
    try await withCache { db, icon in
        try await db.seedCacheSize("a-new", megabytes: 30, access: 3)
        try await db.seedCacheSize("z-old", megabytes: 30, access: 1)
        try await db.seedCacheSize("b-mid", megabytes: 20, access: 2)
        let before = try await db.imageCacheStatus()
        let original = try await db.localSettings()
        let changed = try await db.setImageCacheLimit(.mb50, from: before, at: 1_800_000_000_000)
        let updated = try await db.imageCacheStatus()
        #expect(changed && updated.bytes == before.bytes && updated.count == 4)
        let settings = try await db.localSettings()
        #expect(settings["imageCacheLimit"] == .number(52_428_800) && settings["budget"] == original["budget"])
        let queued = try await db.rows(.syncQueue)
        #expect(queued.map(\.recordID) == ["settings:main"])
        let reduced = try await db.enforceImageCacheLimit()
        #expect(reduced.summary == "2 张 (50.00 MB)")
        let keys = try await db.rows(.images).compactMap { $0["key"]?.string }
        #expect(keys == ["a-new", "b-mid"])
        let bytes = try await db.image(key: "review-icon")
        #expect(bytes == icon)
        let tasks = try await db.rows(.syncQueue)
        #expect(tasks == queued)
    }
}

@Test @MainActor func cacheRefusesStaleConfirmationAndStaleLimit() async throws {
    try await withCache { db, _ in
        let before = try await db.imageCacheStatus()
        try await db.setImageCacheLimit(.mb500, from: before, at: 1_800_000_000_000)
        do {
            try await db.setImageCacheLimit(.mb100, from: before, at: 1_800_000_000_001)
            Issue.record("旧页面不可覆盖新上限")
        } catch LedgerFailure.sourceChanged {}
        let displayed = try await db.imageCacheStatus()
        try await db.seedCacheSize("new", megabytes: 1, access: 42)
        do {
            _ = try await db.clearImageCache(confirmed: displayed)
            Issue.record("图片数量已变化，应要求重新确认")
        } catch LedgerFailure.sourceChanged {}
        let after = try await db.imageCacheStatus()
        #expect(after.count == 2 && after.limit == .mb500)
    }
}

@Test @MainActor func cacheGuestConfirmationExpiresAfterSignIn() async throws {
    try await withCache(pending: false) { db, icon in
        let before = try await db.imageCacheStatus()
        try await db.useMockImageSession()
        do {
            _ = try await db.clearImageCache(confirmed: before)
            Issue.record("登录前的确认不能清空登录后的图片缓存")
        } catch LedgerFailure.sourceChanged {}
        let bytes = try await db.image(key: "review-icon")
        #expect(bytes == icon)
    }
}

@Test @MainActor func cacheClearRollsBackOnFailure() async throws {
    try await withCache { db, icon in
        try await db.seedCacheSize("z", megabytes: 1, access: 1)
        let before = try await db.imageCacheStatus()
        try await db.stopSecondCacheDelete()
        do {
            _ = try await db.clearImageCache(confirmed: before)
            Issue.record("第二张图删除失败时应整批回滚")
        } catch LedgerFailure.database(_) {}
        let after = try await db.imageCacheStatus()
        let original = try await db.image(key: "review-icon")
        #expect(after == before && original == icon)
    }
}

@Test @MainActor func cacheClearDuringDownloadDoesNotRefill() async throws {
    try await withCache { db, icon in
        try await db.useMockImageSession()
        let before = try await db.imageCacheStatus()
        let shown = try await db.attachment(key: "late") { _ in
            _ = try await db.clearImageCache(confirmed: before)
            return ImageDownload(bytes: icon, mime: "image/png")
        }
        let status = try await db.imageCacheStatus()
        #expect(shown == icon && status.count == 0)
    }
}

@Test @MainActor func cacheMaintenanceRunsOnceAfterTenSecondsOffline() async throws {
    try await withCache { db, _ in
        try await db.seedCacheSize("large", megabytes: 210, access: 1)
        let home = LedgerHomeModel(database: db)
        home.syncStatus.online = false
        await home.refresh()
        let start = Date(ms: 1_800_000_000_000)
        await home.preferences.tick(now: start)
        await home.preferences.tick(now: start.addingTimeInterval(9))
        let early = try await db.imageCacheStatus()
        #expect(early.count == 2)
        await home.preferences.tick(now: start.addingTimeInterval(10))
        let first = try await db.imageCacheStatus()
        #expect(first.count == 0)
        try await db.seedCacheSize("next", megabytes: 220, access: 2)
        await home.preferences.tick(now: start.addingTimeInterval(60))
        let next = try await db.imageCacheStatus()
        #expect(next.count == 1)
    }
}

@Test @MainActor func cachePageCancelAndDismiss() async throws {
    try await withCache { db, _ in
        let model = LedgerHomeModel(database: db)
        await model.refresh()
        model.select(.settings)
        model.settingsDestination = .storage
        let page = try #require(model.preferences.imageCache)
        await page.load()
        page.askToClear()
        let pending = try #require(page.confirmation)
        page.confirmation = nil
        #expect(page.status?.count == 1)
        model.settingsDestination = nil
        #expect(model.preferences.imageCache == nil)
        await page.apply(.clear(pending))
        let after = try await db.imageCacheStatus()
        #expect(after.count == 1)
    }
}
